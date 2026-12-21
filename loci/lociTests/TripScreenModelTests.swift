import Connect
import Foundation
import LociConnectProto
import SwiftProtobuf
import Testing

@testable import loci

/// Trip progress as the screen reaches it: the switch, its calls, the lists and the chip.
@MainActor private final class ProgressFakes {
  var switchOn = true
  var keepsNoCopy = false
  /// The server has no GetTripProgress: the switch goes off, as the app's own does.
  var isUnimplemented = false
  /// What MarkStop answers, beyond taking the tick.
  var tick = Loci_Gamification_MarkStopResponse()
  let feedback = PointsFeedback()
  private(set) var reads = 0
  private(set) var completeDayCalls: [String] = []
  private(set) var listRefreshes = 0

  func apply(to environment: inout LiveDayEnvironment) {
    environment.tripProgress = { self.switchOn }
    environment.refreshLists = { self.listRefreshes += 1 }
    environment.marks = StopMarkClient { mark throws(TripRPCError) in await self.answer(mark) }
    environment.progress = TripProgressClient(
      get: { _ throws(TripRPCError) in try await self.read() },
      markSeen: { _, _ throws(TripRPCError) in Loci_Gamification_MarkSeenStopsResponse() },
      completeDay: { _, day, _ throws(TripRPCError) in await self.stamp(day) }
    )
    if keepsNoCopy { environment.tripCache = nil }
  }

  private func answer(_ mark: StopMark) -> Loci_Gamification_MarkStopResponse {
    var response = tick
    response.status = mark.status.proto
    return response
  }

  private func read() throws(TripRPCError) -> Loci_Gamification_GetTripProgressResponse {
    reads += 1
    guard isUnimplemented else { return Loci_Gamification_GetTripProgressResponse() }
    switchOn = false
    throw TripRPCError(code: .unimplemented, message: "")
  }

  /// Day 2 is the last: its stamp finishes the trip.
  private func stamp(_ day: String) -> Loci_Gamification_CompleteTripDayResponse {
    completeDayCalls.append(day)
    var response = Loci_Gamification_CompleteTripDayResponse()
    response.tripCompleted = day == "d2"
    response.pointsAwarded = 30
    return response
  }
}

@MainActor @Suite(.serialized) struct TripScreenModelTests {
  private typealias Trip = Loci_Trip_TripDraft
  private typealias Fixtures = LiveDayFixtures
  private typealias Support = LiveDayTestSupport

  /// GetTrip as the screen calls it: answers when let, with what it is told.
  private actor Loader {
    private var answer: Result<Trip, APIError>
    let gate = Gate()

    init(_ answer: Result<Trip, APIError>) { self.answer = answer }

    func set(_ answer: Result<Trip, APIError>) { self.answer = answer }

    func load() async throws -> Trip {
      // What the server had when it was asked, however late the answer is.
      let answer = answer
      await gate.pass()
      return try answer.get()
    }
  }

  /// How often the lists were told that a draft was kept, or no longer is.
  private final class Synced {
    var flips = 0
  }

  private struct Rig {
    let model: TripScreenModel
    let server: FakeTripServer
    let marks: FakeMarks
    let loader: Loader
    let cache: LocalCache
  }

  private func rig(
    _ trip: Trip,
    cached: Trip? = nil,
    answers: Result<Trip, APIError>? = nil,
    opensOn tab: TripScreenModel.Tab? = nil,
    dayID: String? = nil,
    swapStopID: String? = nil,
    fix: FixPreselect? = nil,
    fixMyDay: @escaping @MainActor () -> Bool = { false },
    fixWait: @escaping @MainActor (@MainActor () -> Bool) async -> Void = { _ in },
    suggestions: Int? = nil,
    synced: Synced? = nil,
    highlights: TripEditHighlights? = nil,
    progress: ProgressFakes? = nil
  ) async -> Rig {
    let suite = UserDefaults(suiteName: "trip-screen-\(UUID().uuidString)") ?? .standard
    let root = FileManager.default.temporaryDirectory.appending(path: "trip-screen-\(UUID().uuidString)")
    let cache = LocalCache(root: root)
    if let cached { try? await cache.put(cached, kind: .trip, id: trip.id) }
    let server = FakeTripServer(trip)
    let marks = FakeMarks()
    let directions = FakeDirections()
    let loader = Loader(answers ?? .success(trip))
    var environment = LiveDayEnvironment(
      loadTrip: { _ in try await loader.load() },
      client: server.client,
      marks: marks.client,
      cache: RouteLegCache(directions: directions.closure, pacing: .init(limit: 10_000)),
      preferences: OriginStore(defaults: suite),
      outbox: StopMarkOutbox(defaults: suite),
      ledger: StopVisitLedger(defaults: suite),
      accountID: { "me" },
      location: .fixed(.denied, access: .denied),
      tripCache: cache,
      suggestions: { _ in suggestions },
      syncLists: { old, new in if old.hasSavedAt != new.hasSavedAt { synced?.flips += 1 } }
    )
    progress?.apply(to: &environment)
    let model = TripScreenModel(
      tripID: trip.id,
      opensOn: tab,
      swapStopID: swapStopID,
      dayID: dayID,
      fix: fix,
      fixMyDay: fixMyDay,
      fixWait: fixWait,
      environment: environment,
      highlights: highlights ?? Self.noEdit(),
      feedback: progress?.feedback ?? PointsFeedback()
    )
    return Rig(model: model, server: server, marks: marks, loader: loader, cache: cache)
  }

  private func cachedTrip(_ rig: Rig) async -> Trip? { await rig.cache.get(Trip.self, kind: .trip, id: "t1")?.value }

  private func twoDays(_ first: [String] = ["a", "b"], _ second: [String] = []) -> Trip {
    Fixtures.trip([
      Fixtures.day("d1", first.enumerated().map { Fixtures.stop($1, north: Double($0)) }),
      Fixtures.day("d2", second.enumerated().map { Fixtures.stop($1, north: Double($0)) }, number: 2),
    ])
  }

  // MARK: Versions

  @Test func aTripReadAnsweredLateNeverReplacesANewerOneOnScreenOrOnThePhone() async throws {
    let trip = Fixtures.trip(stops: ["a", "b", "c"])
    let rig = await rig(trip, cached: trip)
    await rig.loader.gate.hold()
    let loading = Task { await rig.model.load() }
    await rig.loader.gate.arrived(1)

    // The phone's copy is on screen already, and an edit is saved meanwhile.
    let store = try #require(rig.model.store)
    store.drop(stopID: "c", toIndex: 0)
    await store.leave()
    #expect(store.queue.server.version == 2)

    await rig.loader.gate.open()
    await loading.value
    #expect(store.queue.server.version == 2)
    #expect(store.stops.map(\.id) == ["c", "a", "b"])
    #expect(await Support.eventually { await self.cachedTrip(rig)?.version == 2 })
  }

  @Test func anEditIsKeptOnThePhoneForOverviewAndTheNextOpening() async throws {
    let rig = await rig(Fixtures.trip(stops: ["a", "b"]))
    await rig.model.load()
    let store = try #require(rig.model.store)
    store.remove(stopID: "a")
    await store.leave()
    #expect(await Support.eventually { await self.cachedTrip(rig).map { Fixtures.order($0) } == ["b"] })
  }

  // MARK: Who can edit

  @Test func anOwnerWhoIsOfflineIsStillTheOwner() async throws {
    let trip = Fixtures.trip(stops: ["a", "b"])
    let rig = await rig(trip, cached: trip, answers: .failure(.network("offline")))
    await rig.marks.failAlways(TripRPCError(code: .unavailable, message: "offline"))
    await rig.model.load()

    let store = try #require(rig.model.store)
    #expect(rig.model.tab == .day)
    #expect(store.canEdit)
    #expect(store.isOffline)
    await store.mark(stopID: "a", .done)
    #expect(store.stops[0].status == .done)
    await store.leave()
  }

  /// A session that could not be renewed, a profile that did not load: the
  /// trip in hand still says whose it is.
  @Test func anOwnerWhoseSessionCannotBeReadIsStillTheOwner() async throws {
    let trip = Fixtures.trip(stops: ["a"])
    let rig = await rig(trip, cached: trip, answers: .failure(.unauthorized(nil)))
    await rig.model.load()
    #expect(try #require(rig.model.store).canEdit)
  }

  @Test func someoneElsesCachedTripStaysReadOnly() async throws {
    var trip = Fixtures.trip(stops: ["a"])
    trip.owner.id = "someone-else"
    trip.viewerRole = .viewer
    let rig = await rig(trip, cached: trip, answers: .failure(.network("offline")))
    await rig.model.load()
    #expect(try !#require(rig.model.store).canEdit)
  }

  // MARK: Day and Overview

  @Test func choosingAnEmptyDayStaysOnDay() async throws {
    let rig = await rig(twoDays())
    await rig.model.load()
    let store = try #require(rig.model.store)
    store.select(dayID: "d2")
    #expect(rig.model.tab == .day)
    #expect(store.stops.isEmpty)
    // Through Overview and back, too.
    await rig.model.show(.overview)
    await rig.model.show(.day)
    #expect(rig.model.tab == .day)
    #expect(store.dayID == "d2")
  }

  @Test func removingADaysLastStopStaysOnDay() async throws {
    let rig = await rig(twoDays(["a"]))
    await rig.model.load()
    let store = try #require(rig.model.store)
    store.remove(stopID: "a")
    await store.leave()
    await store.start()
    #expect(rig.model.tab == .day)
    #expect(store.dayID == "d1")
    #expect(store.stops.isEmpty)
    await store.leave()
  }

  @Test func theDayEmptiedWhileItLoadsStaysOnDay() async {
    let rig = await rig(twoDays([]), cached: twoDays(["a"]))
    await rig.model.load()
    #expect(rig.model.tab == .day)
  }

  @Test func onlyOpeningAnEmptyTripStartsOnOverview() async {
    let rig = await rig(twoDays([], []))
    await rig.model.load()
    #expect(rig.model.tab == .overview)
    await rig.model.show(.day)
    #expect(rig.model.tab == .day)
  }

  @Test func aDayRemovedElsewhereGivesWayToTheOneThatTookItsPlace() async throws {
    var trip = twoDays(["a"], ["b"])
    trip.days.append(Fixtures.day("d3", [Fixtures.stop("c")], number: 3))
    let rig = await rig(trip)
    await rig.model.load()
    let store = try #require(rig.model.store)
    store.select(dayID: "d2")
    await rig.server.editElsewhere { trip in
      trip.days.remove(at: 1)
      trip.days[1].dayNumber = 2
    }
    await store.reload()
    #expect(rig.model.tab == .day)
    #expect(store.dayID == "d3")
    #expect(store.stops.map(\.id) == ["c"])
  }

  @Test func aLinkToADayOpensOnItAndToAnEmptyOneOnOverview() async throws {
    let trip = Fixtures.trip([
      Fixtures.day("d1", [Fixtures.stop("a")]),
      Fixtures.day("d2", [Fixtures.stop("b")], number: 2),
      Fixtures.day("d3", [], number: 3),
    ])
    let named = await rig(trip, dayID: "d2")
    await named.model.load()
    #expect(named.model.tab == .day)
    #expect(try #require(named.model.store).dayID == "d2")
    let empty = await rig(trip, dayID: "d3")
    await empty.model.load()
    #expect(empty.model.tab == .overview)
  }

  // MARK: Day and Overview edit the same trip

  @Test func anEditOrUndoInOverviewShowsOnDayWhoseNextSaveMeetsNoConflict() async throws {
    let rig = await rig(Fixtures.trip(stops: ["a", "b", "c"]))
    await rig.model.load()
    let store = try #require(rig.model.store)
    await rig.model.show(.overview)

    // Overview removes b, and then puts the trip back from its history.
    await rig.server.editElsewhere { $0 = TripOrder.removing("b", from: $0) }
    rig.model.adoptFromOverview(await rig.server.trip)
    #expect(store.stops.map(\.id) == ["a", "c"])
    await rig.server.editElsewhere { $0 = TripOrder.adding(Fixtures.stop("b"), dayID: "d1", afterStopID: "a", to: $0) }
    rig.model.adoptFromOverview(await rig.server.trip)
    #expect(store.stops.map(\.id) == ["a", "b", "c"])

    await rig.model.show(.day)
    store.drop(stopID: "c", toIndex: 0)
    await store.leave()
    #expect(await rig.server.saveCalls == ["reorder:d1:c,a,b:v3"])
    #expect(store.notice == nil)
  }

  @Test func goingToOverviewHandsItTheOrderJustMadeOnDay() async throws {
    let rig = await rig(Fixtures.trip(stops: ["a", "b", "c"]))
    await rig.model.load()
    let store = try #require(rig.model.store)
    store.drop(stopID: "c", toIndex: 0)
    await rig.model.show(.overview)
    // What Overview is given (`TripScreen`), at the version the server has.
    #expect(Fixtures.order(store.queue.server) == ["c", "a", "b"])
    #expect(await rig.server.trip.version == store.queue.server.version)
  }

  @Test func anEditOnDayThatKeepsADraftTellsTheListsAndOneFromOverviewDoesNot() async throws {
    let synced = Synced()
    let rig = await rig(Fixtures.trip(stops: ["a", "b", "c"]), synced: synced)
    await rig.model.load()
    let store = try #require(rig.model.store)
    // The server keeps a draft with the first edit made to it.
    await rig.server.editElsewhere { $0.savedAt = .init(date: .now) }
    store.remove(stopID: "a")
    await store.leave()
    #expect(await Support.eventually { synced.flips == 1 })

    await rig.server.editElsewhere { $0.clearSavedAt() }
    rig.model.adoptFromOverview(await rig.server.trip)
    for _ in 0..<200 { await Task.yield() }
    #expect(synced.flips == 1)
  }

  @Test func aTickOnADraftReadsTheTripBackOnceSoTheListsHearItIsKept() async throws {
    let synced = Synced()
    let rig = await rig(Fixtures.trip(stops: ["a", "b"]), synced: synced)
    await rig.model.load()
    let store = try #require(rig.model.store)
    // MarkStop answers with no trip, and moves no version.
    await rig.server.change {
      $0.savedAt = .init(date: .now)
      $0.days[0].stops[0].status = .done
    }
    await store.mark(stopID: "a", .done)
    #expect(await Support.eventually { synced.flips == 1 })
    #expect(store.stops[0].status == .done)
    let reads = await rig.server.log.count
    await store.mark(stopID: "b", .skipped)
    for _ in 0..<200 { await Task.yield() }
    #expect(await rig.server.log.count == reads)
  }

  @Test func aTickTheServerTookIsInThePhonesCopy() async throws {
    let rig = await rig(Fixtures.trip(stops: ["a", "b"]))
    await rig.model.load()
    let store = try #require(rig.model.store)
    await rig.server.failNextGets([TripRPCError(code: .unavailable, message: "offline")])
    await store.mark(stopID: "a", .done)
    #expect(await Support.eventually { await self.cachedTrip(rig)?.days[0].stops[0].status == .done })
    #expect(await cachedTrip(rig)?.days[0].stops[0].hasStatusAt == true)
  }

  // MARK: Suggestions

  @Test func overviewSaysHowManySuggestionsWaitOnASharedTrip() async {
    var trip = Fixtures.trip(stops: ["a"])
    trip.members = [Loci_Trip_TripMember(), Loci_Trip_TripMember()]
    let rig = await rig(trip, suggestions: 2)
    await rig.model.load()
    #expect(rig.model.tab == .day)
    #expect(rig.model.overviewTitle == "Overview (2)")
    #expect(rig.model.overviewSpoken == "Overview, 2 suggestions waiting")
  }

  @Test func aTripPlannedAloneAsksNobodyAndSaysNothing() async {
    let rig = await rig(Fixtures.trip(stops: ["a"]), suggestions: 2)
    await rig.model.load()
    #expect(rig.model.overviewTitle == "Overview")
    #expect(rig.model.overviewSpoken == "Overview")
  }

  // MARK: An AI edit's stops (Task 13)

  /// No AI edit waiting, and never the app's own `.shared`.
  private static func noEdit() -> TripEditHighlights { TripEditHighlights(sleep: { try? await Task.sleep(for: $0) }) }

  /// "b", on day 1, just added by an AI edit.
  private func waitingEdit() -> TripEditHighlights {
    let highlights = TripEditHighlights(sleep: { try? await Task.sleep(for: $0) })
    highlights.set(tripID: "t1", added: ["b"], changed: [], version: 1)
    return highlights
  }

  @Test func opensOnOverviewWhenAnEditsStopsAreWaiting() async {
    let edited = await rig(twoDays(), highlights: waitingEdit())
    await edited.model.load()
    #expect(edited.model.tab == .overview)  // where the rings and the scroll are
    #expect(edited.model.store != nil)  // the Day is a tap away
    let plain = await rig(twoDays())
    await plain.model.load()
    #expect(plain.model.tab == .day)
  }

  @Test func aNamedDayStillWinsOverHighlights() async throws {
    let named = await rig(twoDays(["a", "b"], ["c"]), dayID: "d2", highlights: waitingEdit())
    await named.model.load()
    #expect(named.model.tab == .day)
    #expect(try #require(named.model.store).dayID == "d2")
    let asked = await rig(twoDays(), opensOn: .day, highlights: waitingEdit())
    await asked.model.load()
    #expect(asked.model.tab == .day)
  }

  @Test func onTheTripsLiveDayAnEditKeepsTodaysDay() async throws {  // final review M8: the Day draws the rings too
    var today = Fixtures.day("d2", [Fixtures.stop("c")], number: 2)
    today.date = Google_Protobuf_Timestamp(date: try #require(DayTimeline.utcMidnight(ofDayContaining: Date())))
    let live = await rig(Fixtures.trip([Fixtures.day("d1", [Fixtures.stop("a"), Fixtures.stop("b")]), today]), highlights: waitingEdit())
    await live.model.load()
    #expect(live.model.tab == .day)
    #expect(try #require(live.model.store).dayID == "d2")  // today's, not the first day with stops
  }

  @Test func aLinkAboutASuggestionOpensOnOverview() async {
    let rig = await rig(Fixtures.trip(stops: ["a"]), opensOn: .overview)
    #expect(rig.model.tab == .overview)
    await rig.model.load()
    #expect(rig.model.tab == .overview)
    #expect(rig.model.store != nil)
  }
}

/// `?fix=` links: which side they open on, and that they only preselect.
@MainActor @Suite(.serialized) struct TripScreenFixLinkTests {
  private typealias Fixtures = LiveDayFixtures

  private static let closed = FixPreselect(reason: .closed, stopID: "s1")

  /// d1 is not today; d2 is, with a stop to name.
  private func liveTrip(todayIsTravel: Bool = false, hasToday: Bool = true) throws -> Loci_Trip_TripDraft {
    var today = Fixtures.day("d2", [Fixtures.stop("s1"), Fixtures.stop("s2")], number: 2)
    today.travelDay = todayIsTravel
    if hasToday {
      today.date = Google_Protobuf_Timestamp(date: try #require(DayTimeline.utcMidnight(ofDayContaining: Date())))
    } else {
      today.date = Google_Protobuf_Timestamp(date: Date(timeIntervalSinceNow: 10 * 86_400))
    }
    return Fixtures.trip([Fixtures.day("d1", [Fixtures.stop("a")]), today])
  }

  private func model(
    _ trip: Loci_Trip_TripDraft,
    swap: String? = "s1",
    fix: FixPreselect? = closed,
    opensOn tab: TripScreenModel.Tab? = nil,
    switchOn: @escaping @MainActor () -> Bool,
    wait: @escaping @MainActor (@MainActor () -> Bool) async -> Void = { _ in },
    known: @escaping @MainActor () -> Bool = { false },
    loads: Loads = Loads()
  ) -> TripScreenModel {
    let suite = UserDefaults(suiteName: "trip-fix-\(UUID().uuidString)") ?? .standard
    let server = FakeTripServer(trip)
    let environment = LiveDayEnvironment(
      loadTrip: { _ in
        loads.count += 1
        return trip
      },
      client: server.client,
      marks: FakeMarks().client,
      cache: RouteLegCache(directions: FakeDirections().closure, pacing: .init(limit: 10_000)),
      preferences: OriginStore(defaults: suite),
      outbox: StopMarkOutbox(defaults: suite),
      ledger: StopVisitLedger(defaults: suite),
      accountID: { "me" },
      location: .fixed(.denied, access: .denied),
      tripCache: nil
    )
    return TripScreenModel(
      tripID: trip.id,
      opensOn: tab,
      swapStopID: swap,
      fix: fix,
      fixMyDay: switchOn,
      fixWait: wait,
      switchKnown: known,
      environment: environment,
      highlights: TripEditHighlights(sleep: { try? await Task.sleep(for: $0) })
    )
  }

  private final class Flag {
    var on = false
  }

  private final class Loads: @unchecked Sendable {
    var count = 0
  }

  @Test func aFixLinkOpensTodayWithThePickerAndSendsNothing() async throws {
    let loads = Loads()
    let model = model(try liveTrip(), switchOn: { true }, loads: loads)
    #expect(model.tab == nil)
    await model.load()
    #expect(model.tab == .day)
    #expect(model.store?.dayID == "d2")
    #expect(model.swapStopID == nil)
    #expect(model.fix == Self.closed)
    #expect(loads.count == 1)  // the only call: there is no FixDay client to send with
  }

  @Test func withTheSwitchOffAFixLinkIsTodaysSwapLink() async throws {
    let model = model(try liveTrip(), switchOn: { false })
    await model.load()
    #expect(model.tab == .overview)
    #expect(model.swapStopID == "s1")
    #expect(model.fix == nil)
  }

  @Test func theSwitchIsReadWhenTheFirstTripArrives() async throws {
    let flag = Flag()
    let model = model(try liveTrip(), switchOn: { flag.on })
    flag.on = true
    await model.load()
    #expect(model.tab == .day)
    #expect(model.store?.dayID == "d2")
    #expect(model.fix == Self.closed)
  }

  @Test func aColdLaunchWaitsForTheCachedSwitchAndKeepsTheFix() async throws {
    let flag = Flag()
    let model = model(try liveTrip(), switchOn: { flag.on }, wait: { isOn in
      #expect(!isOn())
      flag.on = true  // the cached entitlement is applied within the bound
    })
    await model.load()
    #expect(model.tab == .day)
    #expect(model.fix == Self.closed)
  }

  @Test func theWaitEndsWhenTheSwitchComesOnAndAtTheBoundWhenItNeverDoes() async {
    let flag = Flag()
    let started = ContinuousClock.now
    await TripScreenModel.waitForSwitch({ flag.on }, bound: .milliseconds(150), poll: .milliseconds(10))
    #expect(ContinuousClock.now - started >= .milliseconds(150))
    flag.on = true
    let again = ContinuousClock.now
    await TripScreenModel.waitForSwitch({ flag.on }, bound: .seconds(5), poll: .milliseconds(10))
    #expect(ContinuousClock.now - again < .seconds(1))
  }

  @Test func aFixLinkWithNoDayTodayFallsBackToTheSwapPicker() async throws {
    let model = model(try liveTrip(hasToday: false), switchOn: { true })
    await model.load()
    #expect(model.tab == .overview)
    #expect(model.swapStopID == "s1")
    #expect(model.fix == nil)
  }

  @Test func aTravelDayTodayFallsBackToTheSwapPicker() async throws {
    let model = model(try liveTrip(todayIsTravel: true), switchOn: { true })
    await model.load()
    #expect(model.tab == .overview)
    #expect(model.fix == nil)
  }

  @Test func aLinkThatNamesASideKeepsNoFix() async throws {
    let model = model(try liveTrip(), swap: nil, opensOn: .overview, switchOn: { true })
    #expect(model.fix == nil)
    await model.load()
    #expect(model.tab == .overview)
  }

  @Test func aRainLinkWithNoSwapOpensTodayToo() async throws {
    let rain = FixPreselect(reason: .raining, stopID: nil)
    let model = model(try liveTrip(), swap: nil, fix: rain, switchOn: { true })
    await model.load()
    #expect(model.tab == .day)
    #expect(model.fix == rain)
  }

  /// Final review 3: a link the chips took, or a Day left for Overview, is not applied again.
  @Test func theLinkIsSpentOnceTheChipsTakeIt() async throws {
    let model = model(try liveTrip(), switchOn: { true })
    await model.load()
    #expect(model.fix == Self.closed)
    model.fixFollowed()
    #expect(model.fix == nil)
  }

  @Test func leavingTheDayLetsTheLinkGo() async throws {
    let model = model(try liveTrip(), switchOn: { true })
    await model.load()
    await model.show(.overview)
    await model.show(.day)
    #expect(model.tab == .day)
    #expect(model.fix == nil)
  }

  /// Final review 11: the wait is only for a launch with no answer yet.
  @Test func aKnownSwitchIsNotWaitedFor() async throws {
    let waited = Flag()
    let known = model(try liveTrip(), switchOn: { true }, wait: { _ in waited.on = true }, known: { true })
    await known.load()
    #expect(!waited.on)
    #expect(known.fix == Self.closed)
    let unknown = model(try liveTrip(), switchOn: { true }, wait: { _ in waited.on = true })
    await unknown.load()
    #expect(waited.on)
  }
}

// MARK: - Trip progress

extension TripScreenModelTests {
  /// Kept already, so a first tick does not read the trip back on its own account.
  private func kept(_ trip: Trip) -> Trip {
    var trip = trip
    trip.savedAt = .init(date: .now)
    return trip
  }

  /// Every stop done or skipped, on two days the server never stamped.
  private var allDoneUnstamped: Trip {
    let first = Fixtures.day("d1", [Fixtures.stop("a", status: .done), Fixtures.stop("b", status: .skipped)])
    let second = Fixtures.day("d2", [Fixtures.stop("c", status: .done)], number: 2)
    return kept(Fixtures.trip([first, second]))
  }

  /// As `TripScreen` does when it appears.
  private func appear(_ model: TripScreenModel) async {
    await model.load()
    await model.loadProgress()
  }

  @Test func aTickIsCelebratedWithTheSwitchAsItIsAtThatTick() async throws {
    let fakes = ProgressFakes()
    fakes.switchOn = false
    fakes.tick.dayFinished = true
    fakes.tick.pointsAwarded = 8
    let rig = await rig(kept(Fixtures.trip(stops: ["a", "b", "c"])), progress: fakes)
    await rig.model.load()
    let store = try #require(rig.model.store)

    // Off: today's chip, and nothing is read that is not read today.
    await store.mark(stopID: "a", .done)
    #expect(fakes.feedback.current?.label == TripProgressCopy.stopDone)
    #expect(fakes.feedback.current?.points == 8)
    for _ in 0..<200 { await Task.yield() }
    #expect(await rig.server.log.isEmpty)

    fakes.switchOn = true
    await store.mark(stopID: "b", .done)
    #expect(fakes.feedback.current?.label == TripProgressCopy.dayFinished(1))
    // The stamp is the server's to say.
    #expect(await Support.eventually { await rig.server.log == ["get"] })

    fakes.feedback.dismiss()
    fakes.switchOn = false
    await store.mark(stopID: "c", .done)
    #expect(fakes.feedback.current?.label == TripProgressCopy.stopDone)
  }

  @Test func aWalkThatOutlivesTheScreenStillSaysWhatItsTickPaid() async throws {
    let fakes = ProgressFakes()
    fakes.tick.pointsAwarded = 8
    var rig: Rig? = await rig(kept(Fixtures.trip(stops: ["a"])), progress: fakes)
    await rig?.model.load()
    let store = try #require(rig?.model.store)
    weak let model = rig?.model
    rig = nil
    #expect(model == nil)
    await store.mark(stopID: "a", .done)
    #expect(fakes.feedback.current?.label == TripProgressCopy.stopDone)
  }

  @Test func aFinishingTickOnADraftReadsTheTripOnce() async throws {
    let fakes = ProgressFakes()
    fakes.tick.dayFinished = true
    let rig = await rig(Fixtures.trip(stops: ["a", "b"]), progress: fakes)
    await rig.model.load()
    await rig.model.store?.mark(stopID: "a", .done)
    #expect(await Support.eventually { await !rig.server.log.isEmpty })
    for _ in 0..<200 { await Task.yield() }
    #expect(await rig.server.log == ["get"])
  }

  @Test func aFinishingTickSendsNoHeal() async throws {
    let fakes = ProgressFakes()
    fakes.tick.tripFinished = true
    var trip = kept(Fixtures.trip(stops: ["a", "b"]))
    trip.days[0].stops[0].status = .done
    let rig = await rig(trip, cached: trip, progress: fakes)
    await rig.loader.gate.hold()
    let loading = Task { await appear(rig.model) }
    await rig.loader.gate.arrived(1)
    let store = try #require(rig.model.store)
    await store.mark(stopID: "b", .done)
    // The copy in hand looks "nothing open, not finished", and the read that
    // lands on top of it was answered before the tick.
    #expect(!TripProgress.unstampedDays(store.queue.server).isEmpty)
    await rig.loader.gate.open()
    await loading.value
    #expect(fakes.reads == 1)
    #expect(fakes.completeDayCalls.isEmpty)
  }

  @Test func aTripReadFromTheServerAllDoneButUnstampedHealsOnce() async {
    let fakes = ProgressFakes()
    let rig = await rig(allDoneUnstamped, progress: fakes)
    await appear(rig.model)
    #expect(fakes.reads == 1)
    #expect(fakes.completeDayCalls == ["d1", "d2"])
    #expect(fakes.feedback.current?.label == TripProgressCopy.tripFinished)
    #expect(fakes.feedback.current?.points == 30)
    #expect(await rig.server.log == ["get"])
    await appear(rig.model)
    #expect(fakes.completeDayCalls.count == 2)
  }

  @Test func withNoCopyKeptOnlyAnAnsweredReadHeals() async {
    let answered = ProgressFakes()
    answered.keepsNoCopy = true
    await appear(await rig(allDoneUnstamped, progress: answered).model)
    #expect(answered.completeDayCalls.count == 2)
    let failed = ProgressFakes()
    failed.keepsNoCopy = true
    await appear(await rig(allDoneUnstamped, answers: .failure(.network("offline")), progress: failed).model)
    #expect(failed.reads == 0 && failed.completeDayCalls.isEmpty)
  }

  @Test func aStaleCopyAMemberAndTheSwitchOffHealNothing() async {
    let trip = allDoneUnstamped
    let stale = ProgressFakes()
    await appear(await rig(trip, cached: trip, answers: .failure(.network("offline")), progress: stale).model)
    var shared = trip
    shared.owner = Loci_Social_PublicUser()
    let member = ProgressFakes()
    await appear(await rig(shared, progress: member).model)
    let off = ProgressFakes()
    off.switchOn = false
    await appear(await rig(trip, progress: off).model)
    for fakes in [stale, member, off] { #expect(fakes.reads == 0 && fakes.completeDayCalls.isEmpty) }
  }

  @Test func aScreenCoveredWhileItReadsPicksUpWhereItLeftOffUnlessTicked() async throws {
    let fakes = ProgressFakes()
    let rig = await rig(allDoneUnstamped, progress: fakes)
    await rig.model.load()
    #expect(fakes.reads == 0)
    let covered = Task { await rig.model.loadProgress() }
    covered.cancel()
    await covered.value
    #expect(fakes.completeDayCalls.isEmpty)
    await appear(rig.model)
    #expect(fakes.completeDayCalls == ["d1", "d2"])

    // A stop reopened since the trip was read: that answer is not healed.
    let ticked = ProgressFakes()
    let other = await self.rig(allDoneUnstamped, progress: ticked)
    await other.model.load()
    await other.model.store?.mark(stopID: "a", .open)
    await appear(other.model)
    #expect(ticked.completeDayCalls.isEmpty)
  }

  @Test func aServerWithoutTripProgressIsNotAskedToHeal() async {
    let fakes = ProgressFakes()
    fakes.isUnimplemented = true
    await appear(await rig(allDoneUnstamped, progress: fakes).model)
    #expect(fakes.reads == 1 && fakes.completeDayCalls.isEmpty)
  }

  @Test func leavingAfterATickRefreshesTheListsOnce() async throws {
    let fakes = ProgressFakes()
    let rig = await rig(kept(Fixtures.trip(stops: ["a", "b"])), progress: fakes)
    await rig.model.load()
    await rig.model.left()
    #expect(fakes.listRefreshes == 0)
    let store = try #require(rig.model.store)
    await store.mark(stopID: "a", .done)
    #expect(rig.model.hasTicked)
    await rig.model.left()
    await rig.model.left()
    #expect(fakes.listRefreshes == 1)
    fakes.switchOn = false
    await store.mark(stopID: "b", .done)
    await rig.model.left()
    #expect(fakes.listRefreshes == 1)
  }
}

struct ServerlessRunTests {
  /// The Beta scheme, which CI tests with, is set up for the real server.
  @Test func aTestRunCannotReachAServer() {
    #expect(ServerlessRun.isActive())
    #expect(ConnectTransport.shared.baseURL == ServerlessRun.url)
  }

  @Test func aDesignPreviewCannotReachAServerAndTheAppCan() {
    #expect(ServerlessRun.isActive(arguments: ["loci", "-designPreview", "liveDay"], environment: [:]))
    #expect(!ServerlessRun.isActive(arguments: ["loci"], environment: ["HOME": "/"]))
  }
}
