import Connect
import Foundation
import LociConnectProto
import SwiftProtobuf
import Testing

@testable import loci

@MainActor struct TripEditorTrackingTests {
  private actor Server {
    var calls: [String] = []
    var failure: TripRPCError?
    var listed: [Loci_Trip_TripDraft] = []

    var probe: (@Sendable @MainActor () -> Int)?
    var countsAtList: [Int] = []

    func record(_ call: String) { calls.append(call) }
    func setProbe(_ probe: @escaping @Sendable @MainActor () -> Int) { self.probe = probe }
    func recordCount() async { if let probe { countsAtList.append(await probe()) } }
    func fail(with error: TripRPCError?) { failure = error }
    func set(listed: [Loci_Trip_TripDraft]) { self.listed = listed }
  }

  private nonisolated static func stop(_ id: String, note: String = "") -> Loci_Trip_TripStop {
    var stop = Loci_Trip_TripStop()
    stop.id = id
    stop.name = id
    stop.userNote = note
    return stop
  }

  private nonisolated static func trip(days: [[Loci_Trip_TripStop]], version: Int64 = 3, cities: Int = 1, member: Bool = false) -> Loci_Trip_TripDraft {
    var trip = Loci_Trip_TripDraft()
    trip.id = "trip-1"
    trip.version = version
    trip.days = days.enumerated().map { offset, stops in
      var day = Loci_Trip_TripDay()
      day.id = "day-\(offset + 1)"
      day.dayNumber = Int32(offset + 1)
      day.stops = stops
      return day
    }
    trip.cities = (0..<cities).map { _ in Loci_Trip_TripCity() }
    if member { trip.owner.id = "someone-else" }
    return trip
  }

  /// The trip the fake server answers with: three days, the third with a new id.
  private nonisolated static func next(_ base: Int64) -> Loci_Trip_TripDraft {
    var trip = Self.trip(days: [[Self.stop("a")], [Self.stop("b")], [Self.stop("c")]], version: base + 1)
    trip.days[2].id = "server-day-3"
    return trip
  }

  private func tracking(_ server: Server) -> TripTrackingClient {
    let unused = TripRPCError(code: nil, message: "unused")
    return TripTrackingClient(
      list: { filter, member throws(TripRPCError) in
        await server.record("list \(filter) \(member)")
        await server.recordCount()
        return await server.listed
      },
      get: { _ throws(TripRPCError) in throw unused },
      setKept: { _, _ throws(TripRPCError) in throw unused },
      rename: { id, title, base throws(TripRPCError) in
        await server.record("rename \(id) \(title) v\(base)")
        if let error = await server.failure { throw error }
        return Self.next(base)
      },
      delete: { id throws(TripRPCError) in
        await server.record("delete \(id)")
        if let error = await server.failure { throw error }
      },
      restoreDeleted: { id throws(TripRPCError) in
        await server.record("restoreDeleted \(id)")
        if let error = await server.failure { throw error }
        return Loci_Trip_TripDraft()
      },
      addDay: { id, after, base throws(TripRPCError) in
        await server.record("addDay \(id) after \(after ?? "-") v\(base)")
        if let error = await server.failure { throw error }
        return Self.next(base)
      },
      removeDay: { id, day, base throws(TripRPCError) in
        await server.record("removeDay \(id) \(day) v\(base)")
        if let error = await server.failure { throw error }
        return Self.next(base)
      },
      setStopNote: { id, stop, note, base throws(TripRPCError) in
        await server.record("note \(id) \(stop) \(note) v\(base)")
        if let error = await server.failure { throw error }
        return Self.next(base)
      },
      versions: { _ throws(TripRPCError) in throw unused },
      restoreVersion: { _, _, _ throws(TripRPCError) in throw unused },
      copy: { _ throws(TripRPCError) in throw unused }
    )
  }

  /// An editor over a mutable trip, recording what it adopted, reloaded and invalidated.
  @MainActor private final class Page {
    var trip: Loci_Trip_TripDraft?
    var reloads = 0
    var invalidations = 0
    /// The trips the Live Activity was told to reload from.
    var reloadedActivity: [Loci_Trip_TripDraft] = []
    /// The trips a running walk was told to rebuild from.
    var rebuiltWalk: [Loci_Trip_TripDraft] = []
    let cache = LocalCache(root: FileManager.default.temporaryDirectory.appending(path: "loci-editor-\(UUID().uuidString)"))
    var left = false
    /// What the server answers a reload with.
    var served: Loci_Trip_TripDraft?
    let changes = TripListChanges()
    let toasts: ActionToastCenter

    init(_ trip: Loci_Trip_TripDraft?) {
      self.trip = trip
      toasts = ActionToastCenter(sleep: { _ in try await Task.sleep(for: .seconds(60)) }, isVoiceOverRunning: { false }, announce: { _ in })
    }
  }

  private func actions(_ page: Page, _ client: TripTrackingClient) -> TripEditorActions {
    TripEditorActions(
      client: client,
      current: { page.trip },
      adopt: { page.trip = $0 },
      reload: { page.reloads += 1 },
      invalidateFiltered: { page.invalidations += 1 },
      toasts: page.toasts,
      changes: page.changes,
      cache: page.cache,
      reloadActivity: { page.reloadedActivity.append($0) },
      rebuildWalk: { page.rebuiltWalk.append($0) }
    )
  }

  private final class Box { var editor: TripEditorActions? }

  /// Editor actions wired as TripEditorView wires them: `adopt` and `reload`
  /// both tell the lists through `syncLists`, the one choke point.
  private func viewLike(_ page: Page, _ server: Server) async -> TripEditorActions {
    let box = Box()
    let editor = TripEditorActions(
      client: tracking(server),
      current: { page.trip },
      adopt: { next in
        let old = page.trip
        page.trip = next
        await box.editor?.syncLists(from: old, to: next)
      },
      reload: {
        let old = page.trip
        page.reloads += 1
        if let served = page.served { page.trip = served }
        if let served = page.served { await box.editor?.syncLists(from: old, to: served) }
      },
      invalidateFiltered: { page.invalidations += 1 },
      toasts: page.toasts,
      changes: page.changes,
      cache: page.cache,
      reloadActivity: { page.reloadedActivity.append($0) },
      rebuildWalk: { page.rebuiltWalk.append($0) }
    )
    box.editor = editor
    return editor
  }

  private var plain: Loci_Trip_TripDraft { Self.trip(days: [[Self.stop("a", note: "old")], [Self.stop("b")]]) }

  @Test func unchangedNoteSendsNothing() async {
    let server = Server()
    let page = Page(plain)
    #expect(await actions(page, tracking(server)).setNote(stopID: "a", note: "old") == .unchanged)
    #expect(await server.calls.isEmpty)
    #expect(StopNoteSheet.shouldSave(original: "old", edited: "  old \n") == false)
    #expect(StopNoteSheet.shouldSave(original: "old", edited: "new"))
    #expect(StopNoteSheet.clamped(String(repeating: "x", count: 2500)).count == 2000)
  }

  // MARK: Editor actions

  @Test func editorNoteSendsTheAdoptedVersionAndInvalidatesWhenKeptChanges() async {
    let server = Server()
    let page = Page(plain)
    #expect(await actions(page, tracking(server)).setNote(stopID: "a", note: "new") == .done)
    #expect(await server.calls == ["note trip-1 a new v3"])
    #expect(page.trip?.version == 4)
    // The returned trip is as kept as the one sent: nothing to invalidate.
    #expect(page.invalidations == 0)

    // The server keeps a draft on an edit: the trip it sends back has savedAt.
    let draft = Page(plain)
    var flipped = Self.trip(days: [[Self.stop("a")]], version: 3)
    flipped.savedAt.seconds = 1
    draft.trip = flipped
    // The fake answers with an unkept trip, so a kept trip going unkept also invalidates.
    #expect(await viewLike(draft, server).setNote(stopID: "a", note: "x") == .done)
    #expect(draft.invalidations == 1)
  }

  private func listed(_ server: Server) async {
    var other = Loci_Trip_TripDraft()
    other.id = "listed"
    await server.set(listed: [other])
  }

  @Test func adoptThatFlipsAToKeptRefreshesAllBeforeTheSignalBumpsOnce() async {
    // What apply(), the planner and applyProposal do: adopt, not an editor edit.
    let server = Server()
    let page = Page(plain)
    let changes = page.changes
    await server.setProbe { changes.count }
    await listed(server)
    let editor = await viewLike(page, server)
    var kept = plain
    kept.savedAt.seconds = 1
    await editor.syncLists(from: plain, to: kept)
    #expect(await server.countsAtList == [0])
    #expect(changes.count == 1)
    #expect(page.invalidations == 1)
    #expect(await cached(page, "all") == ["listed"])
  }

  @Test func adoptWithoutAFlipNeitherRefreshesNorBumps() async {
    let server = Server()
    let page = Page(plain)
    let editor = await viewLike(page, server)
    await editor.syncLists(from: plain, to: plain)
    await editor.syncLists(from: nil, to: plain)
    #expect(await server.calls.isEmpty)
    #expect(page.changes.count < 1)
  }

  @Test func anEditThatKeepsADraftBumpsExactlyOnce() async {
    let server = Server()
    let page = Page(plain)
    let changes = page.changes
    await server.setProbe { changes.count }
    await listed(server)
    // The sent trip is kept and the fake answers unkept, so the edit flips it.
    var kept = plain
    kept.savedAt.seconds = 1
    page.trip = kept
    let editor = await viewLike(page, server)
    #expect(await editor.setNote(stopID: "a", note: "x") == .done)
    #expect(changes.count == 1)
    #expect(await server.countsAtList == [0])
    // A rename that flips also bumps once; one that does not flip bumps once too.
    #expect(await editor.rename(to: "Name") == .done)
    #expect(changes.count == 2)
    page.trip = plain
    #expect(await editor.rename(to: "Other") == .done)
    #expect(changes.count == 3)
  }

  @Test func conflictReloadThatFlipsKeptRefreshesAllBeforeTheBump() async {
    let server = Server()
    await server.fail(with: TripRPCError(code: .aborted, message: "version"))
    let page = Page(plain)
    let changes = page.changes
    await server.setProbe { changes.count }
    await listed(server)
    // The other device kept the trip.
    var kept = plain
    kept.savedAt.seconds = 1
    page.served = kept
    let editor = await viewLike(page, server)
    #expect(await editor.setNote(stopID: "a", note: "x") == .conflict)
    #expect(await cached(page, "all") == ["listed"])
    #expect(page.invalidations == 1)
    #expect(changes.count == 1)
    #expect(await server.countsAtList == [0])
  }

  @Test func conflictReloadWithoutAFlipNeitherRefreshesNorBumps() async {
    let server = Server()
    await server.fail(with: TripRPCError(code: .aborted, message: "version"))
    let page = Page(plain)
    page.served = plain
    let editor = await viewLike(page, server)
    #expect(await editor.setNote(stopID: "a", note: "x") == .conflict)
    #expect(page.reloads == 1)
    #expect(!(await server.calls.contains("list unspecified true")))
    #expect(page.changes.count < 1)
  }

  @Test func editorConflictReloadsAndSaysSo() async {
    let server = Server()
    await server.fail(with: TripRPCError(code: .failedPrecondition, message: "version conflict"))
    let page = Page(plain)
    let outcome = await actions(page, tracking(server)).setNote(stopID: "a", note: "new")
    #expect(outcome == .conflict)
    #expect(page.reloads == 1)
    #expect(page.trip == plain)
  }

  @Test func otherFailureIsReturnedToShow() async {
    let server = Server()
    await server.fail(with: TripRPCError(code: .internalError, message: "boom"))
    let page = Page(plain)
    #expect(await actions(page, tracking(server)).addDay() == .failed("boom"))
    #expect(page.reloads == 0)
  }

  @Test func removeDayUsesDayIDFromAdoptedTrip() async {
    let server = Server()
    let page = Page(plain)
    let editor = actions(page, tracking(server))
    // Adding a day adopts the server's trip, whose third day has a new id.
    #expect(await editor.addDay() == .done)
    #expect(await editor.removeDay(dayID: "server-day-3") == .done)
    #expect(await server.calls == ["addDay trip-1 after day-2 v3", "removeDay trip-1 server-day-3 v4"])
    // A day id the adopted trip no longer has sends nothing and says so.
    #expect(await editor.removeDay(dayID: "day-9") == .failed("This trip changed. Try again."))
    #expect(await server.calls.count == 2)
    // The next add goes after the adopted trip's last day.
    #expect(await editor.addDay() == .done)
    #expect(await server.calls.last == "addDay trip-1 after server-day-3 v5")
  }

  @Test func removeDayDisabledOnLastDay() async {
    let single = Self.trip(days: [[Self.stop("a")]])
    #expect(!TripEditorGate.canRemoveDay(trip: single))
    #expect(TripEditorGate.canRemoveDay(trip: plain))
    let server = Server()
    let page = Page(single)
    #expect(await actions(page, tracking(server)).removeDay(dayID: "day-1") == .unchanged)
    #expect(await server.calls.isEmpty)
  }

  @Test func removeDayPromptCountsStops() {
    let one = Self.trip(days: [[Self.stop("a")], [Self.stop("b"), Self.stop("c")]])
    #expect(TripEditorGate.removeDayPrompt(one.days[0]) == "Remove day 1 and its 1 stop?")
    #expect(TripEditorGate.removeDayPrompt(one.days[1]) == "Remove day 2 and its 2 stops?")
  }

  @Test func dayControlsHiddenOnMultiCityTrip() {
    let multi = Self.trip(days: [[Self.stop("a")]], cities: 2)
    #expect(TripEditorGate.canTrack(trip: multi, support: .new))
    #expect(!TripEditorGate.canEditDays(trip: multi, support: .new))
    #expect(TripEditorGate.canEditDays(trip: plain, support: .new))
  }

  @Test func coPlannerCannotEditNoteButSeesIt() {
    let shared = Self.trip(days: [[Self.stop("a", note: "Book ahead")]], member: true)
    #expect(!TripEditorGate.canTrack(trip: shared, support: .new))
    #expect(!TripEditorGate.canEditDays(trip: shared, support: .new))
    #expect(shared.days[0].stops[0].userNote == "Book ahead")
  }

  @Test func oldServerHidesNewActions() {
    for support in [TripTrackingSupport.old, .unknown] {
      #expect(!TripEditorGate.canTrack(trip: plain, support: support))
      #expect(!TripEditorGate.canEditDays(trip: plain, support: support))
    }
    // A copy the server has not confirmed is read-only too.
    #expect(!TripEditorGate.canTrack(trip: plain, support: .new, isConfirmed: false))
  }

  @Test func renameSendsTrimmedTitleOnlyWhenChanged() async {
    let server = Server()
    let page = Page(plain)
    let editor = actions(page, tracking(server))
    #expect(await editor.rename(to: "   ") == .unchanged)
    #expect(await editor.rename(to: "  Lisbon in May ") == .done)
    // A rename refreshes "all" for Home before it tells the lists.
    #expect(await server.calls == ["rename trip-1 Lisbon in May v3", "list unspecified true"])
  }

  private func seed(_ page: Page, _ trips: [Loci_Trip_TripDraft]) async {
    try? await TripListCache.store(trips, filter: .kept, includeMember: true, cache: page.cache)
    try? await TripListCache.store(trips, filter: .unspecified, includeMember: true, cache: page.cache)
  }

  private func cached(_ page: Page, _ id: String) async -> [String]? {
    await page.cache.get(Loci_Trip_ListTripsResponse.self, kind: .trips, id: id)?.value.trips.map(\.id)
  }

  @Test func deleteEvictsBeforeLeavingThenOffersUndo() async {
    let server = Server()
    let page = Page(plain)
    let editor = actions(page, tracking(server))
    await seed(page, [plain])
    let outcome = await editor.delete { page.left = true }
    #expect(outcome == .done)
    #expect(page.left)
    #expect(await cached(page, "kept")?.isEmpty == true)
    #expect(await cached(page, "all")?.isEmpty == true)
    #expect(page.toasts.current?.message == "Trip deleted")
    #expect(page.toasts.current?.actionTitle == "Undo")
  }

  @Test func evictionHappensBeforeLeave() async {
    let server = Server()
    let page = Page(plain)
    await seed(page, [plain])
    var onLeave: [String]?
    var leaving: Task<Void, Never>?
    _ = await actions(page, tracking(server)).delete {
      // The cache read is async; record that leave ran and check the order after.
      leaving = Task { onLeave = await self.cached(page, "kept") }
    }
    await leaving?.value
    #expect(onLeave?.isEmpty == true)
  }

  @Test func undoAfterAnEditorDeleteRestoresAllAndBumpsTheSignal() async {
    let server = Server()
    let page = Page(plain)
    await seed(page, [plain])
    _ = await actions(page, tracking(server)).delete {}
    #expect(await cached(page, "all")?.isEmpty == true)
    let afterDelete = page.changes.count
    await server.set(listed: [plain])
    await page.toasts.performAction()
    #expect(await server.calls == ["delete trip-1", "restoreDeleted trip-1", "list unspecified true"])
    #expect(await cached(page, "all") == ["trip-1"])
    #expect(await cached(page, "kept") == nil)
    #expect(page.changes.count > afterDelete)
  }

  @Test func aVanishedNoteOrDayReloadsAndAsksToTryAgain() async {
    let server = Server()
    let page = Page(plain)
    let editor = actions(page, tracking(server))
    #expect(await editor.setNote(stopID: "gone", note: "x") == .failed("This trip changed. Try again."))
    #expect(await editor.removeDay(dayID: "gone") == .failed("This trip changed. Try again."))
    #expect(page.reloads == 2)
    #expect(await server.calls.isEmpty)
  }

  @Test func noteLimitCountsUnicodeScalars() {
    let family = "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}"
    let long = String(repeating: family, count: 500)
    #expect(long.count == 500)
    #expect(StopNoteSheet.scalarCount(long) == 2500)
    #expect(StopNoteSheet.scalarCount(StopNoteSheet.clamped(long)) == 2000)
  }

  @Test func sheetsAskBeforeDiscardingEdits() {
    #expect(StopNoteSheet.hasChanges(original: "a", edited: "ab"))
    #expect(!StopNoteSheet.hasChanges(original: "a", edited: " a "))
    #expect(RenameTripSheet.hasChanges(original: "Lisbon", edited: "Lisbon trip"))
    #expect(!RenameTripSheet.hasChanges(original: "Lisbon", edited: " Lisbon "))
  }

  @Test func renameBumpsTheSignalButANoteDoesNot() async {
    let server = Server()
    let page = Page(plain)
    let editor = actions(page, tracking(server))
    _ = await editor.setNote(stopID: "a", note: "n")
    #expect(page.changes.count < 1)
    _ = await editor.rename(to: "New name")
    #expect(page.changes.count == 1)
  }

  @Test func failedDeleteStaysAndShowsTheError() async {
    let server = Server()
    await server.fail(with: TripRPCError(code: .internalError, message: "no"))
    let page = Page(plain)
    await seed(page, [plain])
    let outcome = await actions(page, tracking(server)).delete { page.left = true }
    #expect(outcome == .failed("no"))
    #expect(!page.left)
    // Nothing was evicted and the lists were not told anything changed.
    #expect(await cached(page, "kept") == ["trip-1"])
    #expect(await cached(page, "all") == ["trip-1"])
    #expect(page.changes.count < 1)
    #expect(page.toasts.current == nil)
  }

  @Test func failedUndoSaysSoAndChangesNothing() async {
    let server = Server()
    let page = Page(plain)
    let editor = actions(page, tracking(server))
    _ = await editor.delete {}
    // The lists reloaded without the trip after the delete.
    try? await TripListCache.store([], filter: .kept, includeMember: true, cache: page.cache)
    let afterDelete = page.changes.count
    await server.fail(with: TripRPCError(code: .internalError, message: "no"))
    await page.toasts.performAction()
    #expect(page.toasts.current?.message == "Could not restore the trip")
    #expect(await cached(page, "kept")?.isEmpty == true)
    #expect(page.changes.count == afterDelete)
    #expect(await server.calls.contains { $0.hasPrefix("list") } == false)
  }

  // MARK: Drafts survive a failed save

  @Test func aConflictedOrFailedNoteReturnsTheDraft() async {
    let conflict = Server()
    await conflict.fail(with: TripRPCError(code: .failedPrecondition, message: "version conflict"))
    let page = Page(plain)
    let conflicted = await actions(page, tracking(conflict)).setNote(stopID: "a", note: "typed")
    #expect(conflicted == .conflict)
    #expect(conflicted.keepsDraft)

    let failing = Server()
    await failing.fail(with: TripRPCError(code: .internalError, message: "boom"))
    let failed = await actions(Page(plain), tracking(failing)).setNote(stopID: "a", note: "typed")
    #expect(failed == .failed("boom"))
    #expect(failed.keepsDraft)
  }

  @Test func aConflictedOrFailedRenameReturnsTheDraft() async {
    let conflict = Server()
    await conflict.fail(with: TripRPCError(code: .failedPrecondition, message: "version conflict"))
    let conflicted = await actions(Page(plain), tracking(conflict)).rename(to: "Typed title")
    #expect(conflicted == .conflict)
    #expect(conflicted.keepsDraft)

    let failing = Server()
    await failing.fail(with: TripRPCError(code: .internalError, message: "boom"))
    let failed = await actions(Page(plain), tracking(failing)).rename(to: "Typed title")
    #expect(failed == .failed("boom"))
    #expect(failed.keepsDraft)
  }

  @Test func aSavedNoteOrRenameKeepsNoDraft() async {
    let server = Server()
    let page = Page(plain)
    let editor = actions(page, tracking(server))
    let saved = await editor.setNote(stopID: "a", note: "typed")
    #expect(saved == .done)
    #expect(!saved.keepsDraft)
    let renamed = await editor.rename(to: "Another title")
    #expect(renamed == .done)
    #expect(!renamed.keepsDraft)
    #expect(!TripEditorActions.Outcome.unchanged.keepsDraft)
  }

  // MARK: - An AI edit's rings (Task 13)

  @Test func theRingsGoWhenTheTripIsEditedAgain() {
    let highlights = TripEditHighlights(sleep: { try? await Task.sleep(for: $0) })
    highlights.set(tripID: "t1", added: ["s1"], changed: ["s2"], version: 4)
    // An older copy on screen while the edited trip loads: the rings wait for it.
    highlights.clearIfEdited(tripID: "t1", shownVersion: 3)
    #expect(highlights.kind(tripID: "t1", stopID: "s1") == .added)
    // The AI's own version is the trip the rings belong to.
    highlights.clearIfEdited(tripID: "t1", shownVersion: 4)
    #expect(highlights.kind(tripID: "t1", stopID: "s2") == .changed)
    // Another trip moving on leaves these alone.
    highlights.clearIfEdited(tripID: "t2", shownVersion: 9)
    #expect(highlights.version("t1") == 4)
    // The first edit after the AI's.
    highlights.clearIfEdited(tripID: "t1", shownVersion: 5)
    let scrollTarget = highlights.first("t1")
    #expect(highlights.kind(tripID: "t1", stopID: "s1") == nil && highlights.version("t1") == nil && scrollTarget == nil)
  }
}

// MARK: - The Live Activity follows the trip (Task 8)
extension TripEditorTrackingTests {
  /// A skip or a fix keeps the trip a draft: no list flip, yet the Lock Screen must follow it.
  @Test func syncListsReloadsTheActivityWithoutAListFlip() async {
    let server = Server()
    let page = Page(plain)
    let editor = await viewLike(page, server)
    var next = plain
    next.version += 1
    next.days[0].stops[0].status = .skipped
    await editor.syncLists(from: plain, to: next)
    #expect(page.reloadedActivity == [next])
    #expect(await server.calls.isEmpty && page.changes.count < 1)
  }

  /// Final review 4: every trip write moves a running walk with the Lock Screen, flip or not.
  @Test func syncListsRebuildsTheWalkBesideTheActivity() async {
    let server = Server()
    let page = Page(plain)
    let editor = await viewLike(page, server)
    var next = plain
    next.version += 1
    next.days[0].stops[0].status = .skipped
    await editor.syncLists(from: plain, to: next)
    #expect(page.rebuiltWalk == [next])
    #expect(page.reloadedActivity == page.rebuiltWalk)
  }

  /// Follow-up to item 4: the live day's own trips never go back to the walk bound to that store.
  /// A tick does not bump the version, so handing it back through `adoptEdited` wound a second
  /// tick back and the two looped. The lists and the Lock Screen still follow; editor callers still rebuild.
  @Test func theLiveDaysOwnTripsNeverRebuildTheWalk() async {
    let server = Server()
    let page = Page(plain)
    let editor = actions(page, tracking(server))
    let sync = LiveDayEnvironment.liveDaySync { _ in editor }
    var ticked = plain
    ticked.days[0].stops[0].status = .done
    await sync(plain, ticked)
    #expect(page.reloadedActivity == [ticked])
    #expect(page.rebuiltWalk.isEmpty)
    await editor.syncLists(from: plain, to: ticked)
    #expect(page.rebuiltWalk == [ticked])
  }
}
