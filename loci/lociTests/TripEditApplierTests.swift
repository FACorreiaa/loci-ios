import Connect
import Foundation
import LociConnectProto
import Observation
import Testing

@testable import loci

@MainActor struct TripEditApplierTests {
  struct Restore: Equatable, Sendable {
    let tripID: String
    let version: Int64
    let base: Int64
  }

  /// What the fake server was asked. The client's closures run off the main actor.
  private actor Server {
    var restores: [Restore] = []
    var countsAtList: [Int] = []
    var restoreFailure: TripRPCError?

    private var holdsNextList = false
    private var heldList: CheckedContinuation<Void, Never>?
    private var heldWaiters: [CheckedContinuation<Void, Never>] = []

    func restored(_ call: Restore) { restores.append(call) }
    func listed(atCount count: Int) { countsAtList.append(count) }
    func failRestore(with error: TripRPCError?) { restoreFailure = error }

    /// The next `list` call waits for `releaseList`; later calls answer at once.
    func holdNextList() { holdsNextList = true }

    /// Called by `list`: suspends there when a hold is set.
    func gateList() async {
      guard holdsNextList else { return }
      holdsNextList = false
      await withCheckedContinuation { continuation in
        heldList = continuation
        heldWaiters.forEach { $0.resume() }
        heldWaiters = []
      }
    }

    /// Returns once a `list` call is held.
    func untilListHeld() async {
      guard heldList == nil else { return }
      await withCheckedContinuation { heldWaiters.append($0) }
    }

    func releaseList() {
      heldList?.resume()
      heldList = nil
    }
  }

  @MainActor private final class Counter { var count = 0 }

  /// What the injected `capture` was given, in order.
  @MainActor private final class Captured {
    var events: [(event: AnalyticsEvent, properties: [String: Any])] = []
  }

  @MainActor private final class Celebrations {
    var calls: [(finish: Loci_Trip_DayFinish, day: Int?)] = []
  }

  /// The trips the Live Activity was told to reload from, in order.
  @MainActor private final class Reloads {
    var trips: [Loci_Trip_TripDraft] = []
  }

  /// Every seam closed: a fake client, a temp-directory cache, a toast that never expires during the test.
  @MainActor private struct Harness {
    let server = Server()
    let cache = LocalCache(root: FileManager.default.temporaryDirectory.appending(path: "loci-trip-edit-\(UUID().uuidString)"))
    let toasts: ActionToastCenter
    let changes = TripListChanges()
    let highlights = TripEditHighlights()
    let tripChangedCalls = Counter()
    let captured = Captured()
    let celebrations = Celebrations()
    let reloads = Reloads()
    let rebuilds = Reloads()
    let client: TripTrackingClient
    let undo: TripEditUndo

    init() {
      toasts = ActionToastCenter(sleep: { _ in try await Task.sleep(for: .seconds(60)) }, isVoiceOverRunning: { false }, announce: { _ in })
      client = Self.client(server, changes: changes)
      let calls = tripChangedCalls
      let captured = captured
      let reloads = reloads
      let rebuilds = rebuilds
      undo = TripEditUndo(
        client: client,
        cache: cache,
        toasts: toasts,
        changes: changes,
        highlights: highlights,
        tripChanged: { calls.count += 1 },
        capture: { captured.events.append(($0, $1)) },
        reloadActivity: { reloads.trips.append($0) },
        rebuildWalk: { rebuilds.trips.append($0) }
      )
    }

    /// A new applier over the same undo, as after the surface is built again.
    func applier() -> TripEditApplier {
      let calls = tripChangedCalls
      let captured = captured
      let celebrations = celebrations
      let reloads = reloads
      let rebuilds = rebuilds
      return TripEditApplier(
        undo: undo,
        client: client,
        cache: cache,
        toasts: toasts,
        changes: changes,
        highlights: highlights,
        tripChanged: { calls.count += 1 },
        capture: { captured.events.append(($0, $1)) },
        celebrate: { celebrations.calls.append(($0, $1)) },
        reloadActivity: { reloads.trips.append($0) },
        rebuildWalk: { rebuilds.trips.append($0) }
      )
    }

    /// The list bump and the Ask Loci signal, in that order.
    var signals: [Int] { [changes.count, tripChangedCalls.count] }
    var restores: [Restore] { get async { await server.restores } }
    var countsAtList: [Int] { get async { await server.countsAtList } }

    func cachedVersion(_ tripID: String = "t1") async -> Int64? {
      await cache.get(Loci_Trip_TripDraft.self, kind: .trip, id: tripID)?.value.version
    }

    /// A call the test did not expect: records an issue and hands back an error to throw.
    nonisolated private static func fail(_ name: String) -> TripRPCError {
      Issue.record("unexpected \(name)")
      return TripRPCError(code: nil, message: "unused")
    }

    private static func client(_ server: Server, changes: TripListChanges) -> TripTrackingClient {
      TripTrackingClient(
        list: { _, _ throws(TripRPCError) in
          await server.gateList()
          await server.listed(atCount: await MainActor.run { changes.count })
          return []
        },
        get: { _ throws(TripRPCError) in throw fail("get") },
        setKept: { _, _ throws(TripRPCError) in throw fail("setKept") },
        rename: { _, _, _ throws(TripRPCError) in throw fail("rename") },
        delete: { _ throws(TripRPCError) in throw fail("delete") },
        restoreDeleted: { _ throws(TripRPCError) in throw fail("restoreDeleted") },
        addDay: { _, _, _ throws(TripRPCError) in throw fail("addDay") },
        removeDay: { _, _, _ throws(TripRPCError) in throw fail("removeDay") },
        setStopNote: { _, _, _, _ throws(TripRPCError) in throw fail("setStopNote") },
        versions: { _ throws(TripRPCError) in throw fail("versions") },
        restoreVersion: { id, version, base throws(TripRPCError) in
          await server.restored(Restore(tripID: id, version: version, base: base))
          if let error = await server.restoreFailure { throw error }
          // The restore is a new version, above the applied one.
          return TripEvents.trip(id: id, version: base + 1, stops: [("s0", "Miradouro", 1)])
        },
        copy: { _ throws(TripRPCError) in throw fail("copy") }
      )
    }
  }

  /// Prior 3, applied 4, "s1" added, the trip at version 4.
  /// `notFound` adds one place the server could not find.
  private static func edit(
    prior: Int64 = 3,
    applied: Int64 = 4,
    summary: String = "Added 1 stop.",
    notFound: Bool = false,
    awaitsOwner: Bool = false,
    withTrip: Bool = true,
    key: String = "r1"
  ) -> TripEditModel {
    let trip = TripEvents.trip(version: applied, stops: [("s1", "Cafe A Brasileira", 1), ("s2", "LX Factory", 2)])
    let payload = TripEvents.payload(
      prior: prior,
      applied: applied,
      summary: summary,
      added: ["s1"],
      changed: ["s2"],
      unresolved: notFound ? [("Pasteis de Belem", "Lisbon", 2)] : [],
      awaitsOwner: awaitsOwner,
      trip: withTrip ? trip : nil
    )
    return TripEditModel(payload, message: "", key: key)
  }

  /// A fix result as chat sends it: prior 3, applied 4, one skipped stop on day 2, and a finish.
  private static func fixEdit(finish: Loci_Trip_DayFinish? = nil, key: String = "f1") -> TripEditModel {
    let trip = TripEvents.trip(version: 4, stops: [("s1", "Cafe A Brasileira", 1), ("s2", "LX Factory", 2)])
    var payload = TripEvents.payload(prior: 3, applied: 4, summary: "Fixed.", changed: ["s2"], trip: trip)
    payload.changes = [FixDayModelTests.change(.skipped, stop: "s2", why: "Closed.")]
    if let finish { payload.finish = finish }
    return TripEditModel(payload, message: "", key: key)
  }

  private static func finish(points: Int32 = 0, day: Bool = false) -> Loci_Trip_DayFinish {
    var finish = Loci_Trip_DayFinish()
    finish.pointsAwarded = points
    finish.dayFinished = day
    return finish
  }

  @Test func staleUndoOfAFixShowsTheFixLine() async {
    let harness = Harness()
    await harness.server.failRestore(with: TripRPCError(code: .failedPrecondition, message: ""))
    await harness.undo.undo(Self.fixEdit())
    #expect(harness.toasts.current?.message == TripEditCopy.fixUndoStale)
    let plain = Harness()
    await plain.server.failRestore(with: TripRPCError(code: .failedPrecondition, message: ""))
    await plain.undo.undo(Self.edit())
    #expect(plain.toasts.current?.message == TripEditCopy.toastStale)
  }

  @Test func aFinishCelebratesOncePerEdit() async {
    let harness = Harness()
    let applier = harness.applier()
    let edit = Self.fixEdit(finish: Self.finish(points: 10, day: true))
    await applier.applied(edit)
    await applier.applied(edit)
    #expect(harness.celebrations.calls.count == 1)
    #expect(harness.celebrations.calls.first?.day == 2)
    #expect(harness.celebrations.calls.first?.finish.pointsAwarded == 10)
  }

  @Test func onlyAFinishWithSomethingToShowCelebrates() async {
    var unlock = Loci_Achievement_Achievement()
    unlock.title = "Badge"
    var withUnlock = Self.finish()
    withUnlock.unlocked = [unlock]
    let cases: [(Loci_Trip_DayFinish?, Int)] = [
      (nil, 0), (Self.finish(), 0), (Self.finish(points: 5), 1), (Self.finish(day: true), 1), (withUnlock, 1),
    ]
    for (index, item) in cases.enumerated() {
      let harness = Harness()
      await harness.applier().applied(Self.fixEdit(finish: item.0, key: "k\(index)"))
      #expect(harness.celebrations.calls.count == item.1, "case \(index)")
    }
  }

  @Test func aNilDayStillCelebratesPoints() async {
    let harness = Harness()
    let trip = TripEvents.trip(version: 4, stops: [("s1", "A", 1)])
    var payload = TripEvents.payload(prior: 3, applied: 4, summary: "x", trip: trip)
    payload.finish = Self.finish(points: 5)
    await harness.applier().applied(TripEditModel(payload, message: "", key: "n1"))
    #expect(harness.celebrations.calls.count == 1 && harness.celebrations.calls.first?.day == nil)
  }

  @Test func theDefaultCelebrationDrawsTheLabelledChip() {
    let feedback = PointsFeedback()
    TripEditApplier.celebrateDefault(Self.finish(points: 10, day: true), day: 2, on: feedback)
    #expect(feedback.current?.points == 10 && feedback.current?.label == "Day 2 finished")
    let other = PointsFeedback()
    TripEditApplier.celebrateDefault(Self.finish(points: 10, day: true), day: nil, on: other)
    #expect(other.current?.points == 10 && other.current?.label == TripEditCopy.fixSection)
    let none = PointsFeedback()
    TripEditApplier.celebrateDefault(Self.finish(points: 0, day: true), day: 2, on: none)
    #expect(none.current == nil)
  }

  @Test func anAppliedEditWritesTheTripRefreshesAllThenBumpsAndOffersUndo() async {
    let harness = Harness()
    await harness.applier().applied(Self.edit())
    #expect(await harness.cachedVersion() == 4)
    #expect(await harness.countsAtList == [0] && harness.changes.count == 1)  // "all" was fetched before the signal
    #expect(harness.tripChangedCalls.count == 1)
    #expect(harness.highlights.kind(tripID: "t1", stopID: "s1") == .added)
    #expect(harness.highlights.kind(tripID: "t1", stopID: "s2") == .changed)
    #expect(harness.highlights.version("t1") == 4 && harness.highlights.first("t1") == "s1")
    #expect(harness.toasts.current?.message == "Trip updated" && harness.toasts.current?.actionTitle == "Undo")
    #expect(await harness.restores.isEmpty)
  }

  @Test func anEditThatChangedNothingDoesNothing() async {
    let edits = [
      Self.edit(prior: 3, applied: 3, summary: "It's already on day 2."),
      Self.edit(prior: 3, applied: 3, notFound: true),
      Self.edit(prior: 0, applied: 0, summary: ""),
    ]
    #expect(edits.map(\.state) == [.unchanged, .notFound, .failed] && edits.allSatisfy { $0.trip != nil })
    for edit in edits {
      let harness = Harness()
      await harness.applier().applied(edit)
      #expect(await harness.cachedVersion() == nil)
      #expect(harness.signals == [0, 0])
      #expect(await harness.countsAtList.isEmpty)
      #expect(harness.toasts.current == nil && harness.highlights.version("t1") == nil)
    }
  }

  @Test func aCoPlannersEditShowsNoToast() async {
    let harness = Harness()
    await harness.applier().applied(Self.edit(awaitsOwner: true, withTrip: false))
    #expect(harness.toasts.current == nil)
    #expect(await harness.cachedVersion() == nil)
    #expect(harness.signals == [0, 0])
  }

  @Test func aReplayOlderThanTheCacheLeavesTheCacheAlone() async {  // ruling 3
    let harness = Harness()
    try? await harness.cache.put(TripEvents.trip(version: 5), kind: .trip, id: "t1")
    await harness.applier().applied(Self.edit())
    #expect(await harness.cachedVersion() == 5)
    // The same version is not older: it is written.
    try? await harness.cache.put(TripEvents.trip(version: 4, stops: [("old", "Old", 1)]), kind: .trip, id: "t1")
    await harness.applier().applied(Self.edit(key: "r2"))
    let cached = await harness.cache.get(Loci_Trip_TripDraft.self, kind: .trip, id: "t1")?.value
    #expect(cached?.days.first?.stops.first?.id == "s1")
  }

  @Test func aReplayOfTheSameRequestShowsNothingAgain() async {
    let harness = Harness()
    let applier = harness.applier()
    await applier.applied(Self.edit())
    harness.toasts.dismiss()
    harness.highlights.clear(tripID: "t1")
    await applier.applied(Self.edit())
    #expect(harness.toasts.current == nil && harness.highlights.kind(tripID: "t1", stopID: "s1") == nil)
    #expect(harness.changes.count == 1 && harness.tripChangedCalls.count == 1)
  }

  @Test func undoSendsThePriorVersionAgainstTheAppliedOne() async {
    let harness = Harness()
    await harness.applier().applied(Self.edit())
    await harness.undo.undo(Self.edit())
    #expect(await harness.restores == [.init(tripID: "t1", version: 3, base: 4)])
    #expect(harness.undo.status("r1") == .undone)
    #expect(await harness.cachedVersion() == 5)
    #expect(harness.highlights.kind(tripID: "t1", stopID: "s1") == nil)
    #expect(harness.toasts.current?.message == "Change undone" && harness.toasts.current?.actionTitle == nil)
    // The apply and the undo each fetched "all" before their bump.
    #expect(await harness.countsAtList == [0, 1] && harness.changes.count == 2)
    #expect(harness.tripChangedCalls.count == 2)
  }

  @Test func undoFromTheCardAndTheToastRestoresOnce() async {  // ruling 4
    let harness = Harness()
    let edit = Self.edit()
    await harness.applier().applied(edit)
    #expect(harness.toasts.current?.actionTitle == "Undo")  // the toast path is really there
    async let card: Void = harness.undo.undo(edit)
    async let toast: Void = harness.toasts.performAction()
    _ = await (card, toast)
    #expect(await harness.restores.count == 1 && harness.undo.status("r1") == .undone)
  }

  @Test func undoFromTheToastAloneRestores() async {
    let harness = Harness()
    await harness.applier().applied(Self.edit())
    await harness.toasts.performAction()
    #expect(await harness.restores == [.init(tripID: "t1", version: 3, base: 4)])
    #expect(harness.undo.status("r1") == .undone)
    #expect(harness.toasts.current?.message == "Change undone")
  }

  @Test func anUndoDuringTheApplysListFetchIsNotOverwritten() async {
    let harness = Harness()
    let edit = Self.edit()
    let applier = harness.applier()
    await harness.server.holdNextList()
    let applying = Task { await applier.applied(edit) }
    await harness.server.untilListHeld()
    // The card's Undo runs to the end while the apply waits on "all".
    await harness.undo.undo(edit)
    #expect(harness.undo.status("r1") == .undone)
    await harness.server.releaseList()
    await applying.value
    #expect(harness.toasts.current?.message == "Change undone" && harness.toasts.current?.actionTitle == nil)
    #expect(harness.highlights.kind(tripID: "t1", stopID: "s1") == nil)
    #expect(harness.highlights.version("t1") == nil)
    #expect(await harness.restores.count == 1 && harness.undo.status("r1") == .undone)
  }

  @Test func aConflictIsReadFromTheCode() async {  // ruling 8
    let harness = Harness()
    await harness.server.failRestore(with: TripRPCError(code: .failedPrecondition, message: "nothing about versions here"))
    await harness.undo.undo(Self.edit())
    #expect(harness.undo.status("r1") == .stale)
    #expect(harness.toasts.current?.message == "This trip has changed since. Use History on the trip to go back.")
    #expect(harness.signals == [0, 0])

    let other = Harness()
    await other.server.failRestore(with: TripRPCError(code: .internalError, message: "trip version conflict"))
    await other.undo.undo(Self.edit())
    #expect(other.undo.status("r1") == .failed && other.toasts.current == nil)
    await other.server.failRestore(with: nil)
    await other.undo.undo(Self.edit())  // a failed undo can be tried again
    #expect(await other.restores.count == 2 && other.undo.status("r1") == .undone)
  }

  @Test func aReplayAfterUndoShowsNothingAgain() async {  // Review Focus 4
    let harness = Harness()
    await harness.applier().applied(Self.edit())
    await harness.undo.undo(Self.edit())
    harness.toasts.dismiss()
    // A new applier, same undo: as after the surface is built again.
    await harness.applier().applied(Self.edit())
    #expect(harness.toasts.current == nil && harness.undo.status("r1") == .undone)
    #expect(harness.highlights.kind(tripID: "t1", stopID: "s1") == nil)
    #expect(await harness.cachedVersion() == 5)  // the replay's v4 is older than the restore
  }

  @Test func highlightsExpireAfterTenMinutes() {
    var now = Date(timeIntervalSince1970: 1_000_000)
    let highlights = TripEditHighlights(now: { now })
    highlights.set(tripID: "t1", added: ["s1"], changed: ["s1", "s2"], version: 4)
    #expect(highlights.kind(tripID: "t1", stopID: "s1") == .added)  // added wins over changed
    #expect(highlights.kind(tripID: "t1", stopID: "s2") == .changed)
    #expect(highlights.kind(tripID: "t1", stopID: "s3") == nil && highlights.kind(tripID: "t2", stopID: "s1") == nil)
    now += 599
    #expect(highlights.kind(tripID: "t1", stopID: "s1") == .added)
    now += 2
    #expect(highlights.kind(tripID: "t1", stopID: "s1") == nil && highlights.kind(tripID: "t1", stopID: "s2") == nil)
    let scrollTarget = highlights.first("t1")
    #expect(highlights.version("t1") == nil && scrollTarget == nil)
    #expect(TripEditHighlights.lifetime == .seconds(600))
  }

  // MARK: - Analytics (Task 13)

  @Test func reportsAnAppliedEditAndItsUndoWithCountsOnly() async {
    let harness = Harness()
    let edit = Self.edit(notFound: true)
    #expect(edit.state == .applied)
    let applier = harness.applier()
    await applier.applied(edit)
    await applier.applied(edit)  // a replay is not a second edit
    #expect(harness.captured.events.map(\.event) == [.tripEditApplied])
    await harness.undo.undo(edit)
    #expect(harness.captured.events.map(\.event) == [.tripEditApplied, .tripEditUndone])
    for (_, properties) in harness.captured.events {
      // Counts and nothing else: no summary, no place names, no ids.
      #expect(properties.values.allSatisfy { $0 is Int })
      #expect(properties as? [String: Int] == ["added": 1, "changed": 1, "unresolved": 1])
    }
  }

  @Test func anEditThatChangedNothingReportsNothing() async {
    let harness = Harness()
    await harness.applier().applied(Self.edit(prior: 3, applied: 3, summary: "It's already on day 2."))
    await harness.applier().applied(Self.edit(awaitsOwner: true, withTrip: false))
    #expect(harness.captured.events.isEmpty)
  }

  @Test func theEventsHaveTheWebsNames() {
    #expect(AnalyticsEvent.tripEditApplied.rawValue == "trip_edit_applied")
    #expect(AnalyticsEvent.tripEditUndone.rawValue == "trip_edit_undone")
    #expect(AnalyticsEvent.tripEditSearchInstead.rawValue == "trip_edit_search_instead")
    #expect(AnalyticsEvent.tripPickChosen.rawValue == "trip_pick_chosen")
  }

  // MARK: - Rings that run out (Task 4 review)

  /// A sleep the test ends: each call waits until `ring()` lets the oldest one go.
  private actor Alarm {
    private(set) var asked: [Duration] = []
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func sleep(_ duration: Duration) async {
      asked.append(duration)
      await withCheckedContinuation { waiting.append($0) }
    }

    var count: Int { waiting.count }

    func ring() {
      guard !waiting.isEmpty else { return }
      waiting.removeFirst().resume()
    }
  }

  /// Set by an observation's `onChange`, which runs off any actor.
  private final class Flag: @unchecked Sendable { var isSet = false }

  private static func untilAsleep(_ alarm: Alarm, count: Int) async {
    for _ in 0..<1000 where await alarm.count < count { await Task.yield() }
  }

  @Test func theRingsGoWhenTheyRunOutWithNothingElseRedrawing() async {
    var now = Date(timeIntervalSince1970: 1_000_000)
    let alarm = Alarm()
    let highlights = TripEditHighlights(now: { now }, sleep: { await alarm.sleep($0) })
    highlights.set(tripID: "t1", added: ["s1"], changed: [], version: 4)
    await Self.untilAsleep(alarm, count: 1)
    #expect(await alarm.asked == [TripEditHighlights.lifetime])
    // What a row reads; its view redraws when this observation fires.
    let redrawn = Flag()
    withObservationTracking { _ = highlights.kind(tripID: "t1", stopID: "s1") } onChange: { redrawn.isSet = true }
    now += 600
    await alarm.ring()
    for _ in 0..<1000 where !redrawn.isSet { await Task.yield() }
    #expect(redrawn.isSet)
    #expect(highlights.kind(tripID: "t1", stopID: "s1") == nil)
  }

  @Test func aNewerEditKeepsItsRingsWhenTheOlderOnesTimeRunsOut() async {
    var now = Date(timeIntervalSince1970: 1_000_000)
    let alarm = Alarm()
    let highlights = TripEditHighlights(now: { now }, sleep: { await alarm.sleep($0) })
    highlights.set(tripID: "t1", added: ["s1"], changed: [], version: 4)
    await Self.untilAsleep(alarm, count: 1)
    now += 300
    highlights.set(tripID: "t1", added: ["s2"], changed: [], version: 5)
    await Self.untilAsleep(alarm, count: 2)
    await alarm.ring()  // the first edit's ten minutes
    for _ in 0..<50 { await Task.yield() }
    #expect(highlights.kind(tripID: "t1", stopID: "s2") == .added && highlights.version("t1") == 5)
  }
}

// MARK: - The Live Activity follows the trip (Task 8)
extension TripEditApplierTests {
  @Test func anAppliedEditReloadsTheActivity() async {
    let harness = Harness()
    await harness.applier().applied(Self.edit())
    #expect(harness.reloads.trips.map(\.version) == [4])
    #expect(harness.reloads.trips.first?.days.flatMap(\.stops).map(\.id) == ["s1", "s2"])
  }

  @Test func undoReloadsTheActivityWithTheRestoredTrip() async {
    let harness = Harness()
    await harness.applier().applied(Self.edit())
    await harness.undo.undo(Self.edit())
    #expect(harness.reloads.trips.map(\.version) == [4, 5])
    #expect(harness.reloads.trips.last?.days.flatMap(\.stops).map(\.id) == ["s0"])
    // A refused restore changes nothing on the Lock Screen.
    let refused = Harness()
    await refused.server.failRestore(with: TripRPCError(code: .failedPrecondition, message: ""))
    await refused.undo.undo(Self.edit())
    #expect(refused.reloads.trips.isEmpty)
  }

  @Test func aReplayOlderThanTheCacheDoesNotReload() async {
    let harness = Harness()
    try? await harness.cache.put(TripEvents.trip(version: 5), kind: .trip, id: "t1")
    await harness.applier().applied(Self.edit())
    #expect(harness.reloads.trips.isEmpty)
  }
}

// MARK: - A running walk follows the trip (Task 9)
extension TripEditApplierTests {
  @Test func anAppliedEditRebuildsTheWalk() async {
    let harness = Harness()
    await harness.applier().applied(Self.edit())
    #expect(harness.rebuilds.trips.map(\.version) == [4])
    #expect(harness.rebuilds.trips.first?.days.flatMap(\.stops).map(\.id) == ["s1", "s2"])
    // An older replay leaves a walk where it is, as it leaves the Lock Screen.
    let older = Harness()
    try? await older.cache.put(TripEvents.trip(version: 5), kind: .trip, id: "t1")
    await older.applier().applied(Self.edit())
    #expect(older.rebuilds.trips.isEmpty)
  }

  @Test func undoRebuildsTheWalkWithTheRestoredTrip() async {
    let harness = Harness()
    await harness.applier().applied(Self.edit())
    await harness.undo.undo(Self.edit())
    #expect(harness.rebuilds.trips.map(\.version) == [4, 5])
    #expect(harness.rebuilds.trips.last?.days.flatMap(\.stops).map(\.id) == ["s0"])
    let refused = Harness()
    await refused.server.failRestore(with: TripRPCError(code: .failedPrecondition, message: ""))
    await refused.undo.undo(Self.edit())
    #expect(refused.rebuilds.trips.isEmpty)
  }

  /// Final review 4: the one write an applied edit and a confirmed Ask Loci card share.
  @Test func aWrittenTripIsCachedAndFollowedUnlessTheCacheIsNewer() async {
    let harness = Harness()
    let trip = TripEvents.trip(version: 4)
    #expect(await harness.applier().write(trip))
    #expect(await harness.cachedVersion() == 4)
    #expect(harness.reloads.trips.map(\.version) == [4] && harness.rebuilds.trips.map(\.version) == [4])
    let older = Harness()
    try? await older.cache.put(TripEvents.trip(version: 5), kind: .trip, id: "t1")
    #expect(await !older.applier().write(trip))
    #expect(await older.cachedVersion() == 5)
    #expect(older.reloads.trips.isEmpty && older.rebuilds.trips.isEmpty)
  }
}
