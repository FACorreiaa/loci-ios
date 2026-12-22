import Connect
import CoreLocation
import Foundation
import LociConnectProto
import SwiftProtobuf
import Testing

@testable import loci

/// The trip screen as trip progress opens it.
@MainActor struct TripScreenProgressTests {
  private typealias Fixtures = LiveDayFixtures

  private struct Rig {
    let model: TripScreenModel
    let server: FakeTripServer
    let marks: FakeMarks
    let progress: FakeProgress
    /// GetTrip as the screen opens with it: answers when let.
    let load: Gate
    let cache: LocalCache
  }

  private func rig(_ trip: Loci_Trip_TripDraft, opensOn tab: TripScreenModel.Tab? = nil, account: String = "me", cutOffIn city: String? = nil, dayID: String? = nil) -> Rig {
    let suite = UserDefaults(suiteName: "trip-screen-progress-\(UUID().uuidString)") ?? .standard
    let directions = FakeDirections()
    let server = FakeTripServer(trip)
    let marks = FakeMarks()
    let progress = FakeProgress()
    let load = Gate()
    let cache = LocalCache(root: FileManager.default.temporaryDirectory.appending(path: "trip-screen-progress-\(UUID().uuidString)"))
    var environment = LiveDayEnvironment(
      loadTrip: { _ in
        await load.pass()
        return trip
      },
      client: server.client,
      marks: marks.client,
      cache: RouteLegCache(directions: directions.closure, pacing: .init(limit: 10_000)),
      preferences: OriginStore(defaults: suite),
      outbox: StopMarkOutbox(defaults: suite),
      ledger: StopVisitLedger(defaults: suite),
      accountID: { account },
      location: .fixed(.denied, access: .denied),
      tripCache: cache
    )
    environment.tripProgress = { progress.offer.isOn }
    environment.refreshLists = {}
    environment.progress = progress.client
    let model = TripScreenModel(
      tripID: trip.id,
      opensOn: tab,
      dayID: dayID,
      environment: environment,
      highlights: TripEditHighlights(sleep: { try? await Task.sleep(for: $0) }),
      feedback: PointsFeedback(),
      resumeLeftCity: { $0 == trip.id ? city : nil }
    )
    return Rig(model: model, server: server, marks: marks, progress: progress, load: load, cache: cache)
  }

  @Test func aTripOpenedFromTheBandLandsOnOverviewNotDayOne() async {
    var first = Fixtures.day("d1", [Fixtures.stop("a", status: .done), Fixtures.stop("b", north: 1)])
    first.date = Google_Protobuf_Timestamp(date: Date(timeIntervalSinceNow: -30 * 86_400))
    let trip = Fixtures.trip([first])
    // Without the link's side, this past trip opens on its Day.
    #expect(LiveDayFormat.opening(for: trip) == .day(id: "d1"))

    let model = rig(trip, opensOn: .overview).model
    await model.load()

    #expect(model.tab == .overview)
    #expect(model.store != nil, "the Day is still one tab away")
    #expect(model.leftovers == nil, "the band starts no walk")
  }

  /// A walk brought back names its day, which may have been taken out since.
  @Test func aDayTheTripNoLongerHasOpensTheTripAsUsual() async throws {
    let named = rig(twoDays, dayID: "d2").model
    await named.load()
    #expect(named.tab == .day)
    #expect(try #require(named.store).dayID == "d2")

    let usual = rig(twoDays).model
    await usual.load()
    let gone = rig(twoDays, dayID: "gone").model
    await gone.load()
    #expect(gone.tab != nil && gone.tab == usual.tab)
    #expect(try #require(gone.store).dayID == usual.store?.dayID)
  }

  // MARK: Pick up

  @Test func theHeadersButtonOpensTheWalk() async throws {
    let model = rig(twoDays).model
    await model.load()
    #expect(model.leftovers == nil, "loading opens no walk")
    let press = try #require(model.overviewLive?.onPickUp)
    press()
    let opened = try #require(model.leftovers)
    #expect(opened.city == nil)
    model.pickUp()
    #expect(model.leftovers == opened, "a second tap opens nothing more")
  }

  @Test func noButtonAndNoWalkWithTheSwitchOffForAMemberOrWithNoDays() async {
    var shared = twoDays
    shared.owner.id = "someone-else"
    let off = rig(twoDays, cutOffIn: "lisbon")
    off.progress.offer.end()
    for rig in [off, rig(shared, cutOffIn: "lisbon"), rig(Fixtures.trip([]), cutOffIn: "lisbon")] {
      await rig.model.load()
      #expect(rig.model.leftovers == nil, "nor is a walk that was cut off brought back")
      rig.model.pickUp()
      #expect(rig.model.leftovers == nil)
      #expect(rig.model.overviewLive?.onPickUp == nil)
      #expect(rig.model.tab != nil)
    }
  }

  @Test func theButtonGoesWhenTheServerTakesTheFeatureBack() async throws {
    let rig = rig(twoDays)
    await rig.model.load()
    let pressed = try #require(rig.model.overviewLive?.onPickUp)
    rig.progress.offer.end()
    #expect(rig.model.overviewLive?.onPickUp == nil)
    pressed()
    #expect(rig.model.leftovers == nil)
  }

  @Test func aCutOffLeftoversWalkReopensOnItsCity() async {
    let model = rig(twoDays, cutOffIn: "lisbon").model
    await model.load()
    #expect(model.leftovers?.city == "lisbon")
    // Left, it stays left.
    model.leftovers = nil
    await model.load()
    #expect(model.leftovers == nil)
  }

  /// Its last stop was ticked from the Lock Screen after the app was killed, or has no position:
  /// the walk would open on another city, or on nothing to walk, at every visit.
  @Test func aCutOffWalkWithNothingToWalkInItsCityStaysAway() async {
    let seen = rig(twoDays, cutOffIn: "porto").model
    await seen.load()
    #expect(seen.leftovers == nil)

    var unplaced = twoDays
    unplaced.days[1].cityName = "Porto"
    unplaced.days[1].stops[0].clearLatitude()
    unplaced.days[1].stops[0].clearLongitude()
    let model = rig(unplaced, cutOffIn: "porto").model
    await model.load()
    #expect(model.leftovers == nil)
  }

  /// The walk covers this screen, which ends the screen's own reads: it waits for them.
  @Test func aCutOffWalkWaitsForTheTripToBeRead() async throws {
    let rig = rig(twoDays, cutOffIn: "lisbon")
    try await rig.cache.put(twoDays, kind: .trip, id: twoDays.id)
    await rig.load.hold()
    let loading = Task { await rig.model.load() }
    await rig.load.arrived(1)
    #expect(rig.model.store != nil)
    #expect(rig.model.leftovers == nil)
    await rig.load.open()
    await loading.value
    #expect(rig.model.leftovers?.city == "lisbon")
  }

  // MARK: What Overview takes from the Day

  /// Two days, kept already so a first tick does not read the trip back.
  private var twoDays: Loci_Trip_TripDraft {
    var trip = Fixtures.trip([
      Fixtures.day("d1", [Fixtures.stop("a"), Fixtures.stop("b", north: 1)]),
      Fixtures.day("d2", [Fixtures.stop("c", north: 2)], number: 2),
    ])
    trip.savedAt = .init(date: .now)
    return trip
  }

  @Test func overviewsWalkGetsTheDayScreensTicks() async throws {
    let trip = twoDays
    let rig = rig(trip, opensOn: .overview)
    #expect(rig.model.overviewLive == nil, "no trip yet, so nothing to tick")
    await rig.model.load()
    let live = try #require(rig.model.overviewLive)
    let ticks = try #require(live.ticks(WalkDay.from(trip: trip, day: trip.days[0])))
    #expect(ticks.tripID == trip.id)
    #expect(ticks.dayID == "d1")
    #expect(ticks.accountID == "me")
    await ticks.mark("b", .done)
    #expect(await rig.marks.sent.last?.stopID == "b")
    #expect(await rig.marks.sent.last?.dayID == "d1")
    // One store: Overview and the Day show the walk's tick.
    #expect(live.status("b") == .done)
    #expect(rig.model.store?.stops.first { $0.id == "b" }?.status == .done)
    #expect(live.trip().id == trip.id)
    #expect(live.trip().days[0].stops[1].status == .done)
  }

  @Test func aTickFromOverviewOnAnotherDayLeavesTheDayShown() async throws {
    let rig = rig(twoDays, opensOn: .overview)
    await rig.model.load()
    let live = try #require(rig.model.overviewLive)
    await live.markAnywhere("c", .done)
    #expect(await rig.marks.sent.last?.dayID == "d2")
    #expect(live.status("c") == .done)
    #expect(rig.model.store?.dayID == "d1")
  }

  @Test func reloadingFromOverviewReadsThroughTheStoreAndMarksTheListsStale() async throws {
    let rig = rig(twoDays, opensOn: .overview)
    await rig.model.load()
    #expect(!rig.model.hasTicked)
    await rig.server.change { $0.days[0].stops[0].status = .done }
    let live = try #require(rig.model.overviewLive)
    await live.reload()
    #expect(await rig.server.log == ["get"])
    #expect(live.status("a") == .done)
    #expect(rig.model.hasTicked)
  }

  @Test func noTicksForAMemberASignedOutPhoneOrAnotherTripsDay() async throws {
    let trip = twoDays
    let day = WalkDay.from(trip: trip, day: trip.days[0])

    var shared = trip
    shared.owner.id = "someone-else"
    let member = rig(shared)
    await member.model.load()
    #expect(try #require(member.model.overviewLive).ticks(day) == nil)

    let signedOut = rig(trip, account: "")
    await signedOut.model.load()
    #expect(try #require(signedOut.model.overviewLive).ticks(day) == nil)

    let mine = rig(trip)
    await mine.model.load()
    let live = try #require(mine.model.overviewLive)
    var other = trip
    other.id = "t2"
    #expect(live.ticks(WalkDay.from(trip: other, day: other.days[0])) == nil)
    // A walk over what is left is on no one day.
    #expect(live.ticks(WalkDay.leftovers(trip: trip, city: "lisbon", order: ["a"])) == nil)
    #expect(live.ticks(day) != nil)
  }

  /// Overview reads the trip as the walk pops back to it. An answer from before
  /// a tick has the walk's own version, and must not open that stop again.
  @Test func anUnchangedTripReadInOverviewDoesNotUndoTheWalksTick() async throws {
    let trip = twoDays
    let rig = rig(trip, opensOn: .overview)
    await rig.model.load()
    let live = try #require(rig.model.overviewLive)
    let day = WalkDay.from(trip: trip, day: trip.days[0])
    let ticks = try #require(live.ticks(day))
    let navigator = WalkNavigator(directions: { from, to in
      WalkNavigator.Leg(coordinates: [from, to], meters: WalkingRoute.distance(from, to), expectedTravelTime: 120)
    })
    let sessions = WalkSessionStore(defaults: UserDefaults(suiteName: "overview-walk-\(UUID().uuidString)") ?? .standard)
    let walk = StopWalk(navigator: navigator, live: false, sessions: sessions)
    await walk.start(day, from: Fixtures.baixa, ticks: ticks)
    await ticks.mark("b", .done)

    // As `TripEditorView.reload` does: the Day first, then the walk.
    rig.model.adoptFromOverview(trip)
    await walk.rebuild(from: trip)
    #expect(live.status("b") == .done)
    #expect(walk.visited == [1])

    // An edit moves the version, with or without new stops: the walk follows it, once.
    var renamed = trip
    renamed.version = 2
    renamed.days[0].stops[1].status = .done
    await walk.rebuild(from: renamed)
    await ticks.mark("a", .done)
    await walk.rebuild(from: renamed)
    #expect(live.status("a") == .done)
    var edited = renamed
    edited.version = 3
    edited.days[0].stops[0].status = .done
    edited.days[0].stops.append(Fixtures.stop("new", north: 3))
    await walk.rebuild(from: edited)
    #expect(walk.stops.map(\.id) == ["a", "b", "new"])
    #expect(live.status("new") == .open)
  }

  // MARK: The finish heal

  /// All seen, never stamped.
  private func allDone(_ first: [String], _ second: [String] = []) -> Loci_Trip_TripDraft {
    var trip = Fixtures.trip([Fixtures.day("d1", first.map { Fixtures.stop($0, status: .done) })])
    if !second.isEmpty { trip.days.append(Fixtures.day("d2", second.map { Fixtures.stop($0, status: .done) }, number: 2)) }
    trip.savedAt = .init(date: .now)
    return trip
  }

  /// Another screen covers this one while it reads the progress; the trip
  /// changes meanwhile and is read again; then the screen is back.
  private func coverAndReturn(_ rig: Rig, while change: () async -> Void) async throws {
    await rig.model.load()
    await rig.progress.gate.hold()
    let covered = Task { await rig.model.loadProgress() }
    await rig.progress.gate.arrived(1)
    covered.cancel()
    await rig.progress.gate.open()
    await covered.value
    await change()
    try await #require(rig.model.store).reload()
    await rig.model.load()
    await rig.model.loadProgress()
    #expect(await rig.progress.reads == 1, "the read outlived the screen that asked")
  }

  @Test func aDayReopenedElsewhereWhileTheScreenWasCoveredIsNotStamped() async throws {
    // A tick moves no version.
    let rig = rig(allDone(["a"]))
    try await coverAndReturn(rig) { await rig.server.change { $0.days[0].stops[0].status = .open } }
    #expect(await rig.progress.completeDayCalls.isEmpty)
  }

  @Test func aDayReopenedElsewhereHoldsBackTheOtherDaysToo() async throws {
    // Nothing is stamped while a stop of the trip is open.
    let rig = rig(allDone(["a"], ["b"]))
    try await coverAndReturn(rig) { await rig.server.change { $0.days[0].stops[0].status = .open } }
    #expect(await rig.progress.completeDayCalls.isEmpty)
  }

  @Test func aDayStampedElsewhereWhileTheScreenWasCoveredIsNotSentAgain() async throws {
    let rig = rig(allDone(["a"], ["b"]))
    try await coverAndReturn(rig) { await rig.server.change { $0.days[0].completedAt = .init(date: .now) } }
    #expect(await rig.progress.completeDayCalls == ["d2"])
  }

  @Test func aTripEditedWhileTheScreenWasCoveredIsHealedAsItIsNow() async throws {
    let rig = rig(allDone(["a", "b"]))
    try await coverAndReturn(rig) { await rig.server.editElsewhere { $0 = TripOrder.removing("b", from: $0) } }
    #expect(await rig.progress.completeDayCalls == ["d1"])

    // A stop nobody has walked joined the day.
    let grown = self.rig(allDone(["a"]))
    try await coverAndReturn(grown) { await grown.server.editElsewhere { $0.days[0].stops.append(Fixtures.stop("b", north: 1)) } }
    #expect(await grown.progress.completeDayCalls.isEmpty)
  }

  @Test func anAnswerOlderThanTheTripInHandHealsNothing() async throws {
    var trip = allDone(["a"])
    trip.days[0].stops += [Fixtures.stop("b", north: 1), Fixtures.stop("c", north: 2)]
    let rig = rig(trip)
    try await rig.cache.put(trip, kind: .trip, id: trip.id)
    await rig.load.hold()
    let loading = Task { await rig.model.load() }
    await rig.load.arrived(1)

    // An edit and then a tick, on the phone's copy: its last open stop is done here alone.
    let store = try #require(rig.model.store)
    store.remove(stopID: "c")
    await store.leave()
    await store.mark(stopID: "b", .done)
    await rig.load.open()
    await loading.value
    #expect(store.queue.server.version == 2)
    #expect(!TripProgress.unstampedDays(store.queue.server).isEmpty)

    await rig.model.loadProgress()
    #expect(await rig.progress.completeDayCalls.isEmpty)
  }

  @Test func aStopReopenedWhileTheTripLoadsIsNotStampedFromTheReadBeforeIt() async throws {
    let trip = allDone(["a"])
    let rig = rig(trip)
    try await rig.cache.put(trip, kind: .trip, id: trip.id)
    await rig.load.hold()
    let loading = Task { await rig.model.load() }
    await rig.load.arrived(1)
    let store = try #require(rig.model.store)
    await store.mark(stopID: "a", .open)
    #expect(await rig.marks.sent.map(\.status) == [.open])
    // A tick moves no version, so the older read is taken.
    await rig.load.open()
    await loading.value
    #expect(!TripProgress.unstampedDays(store.queue.server).isEmpty)

    await rig.model.loadProgress()
    #expect(await rig.progress.completeDayCalls.isEmpty)
    #expect(await rig.progress.reads == 1)
  }

  // MARK: The heal and the header's read

  /// Overview's header asks first, and its read is held; then the screen asks.
  private func headerReadsThenScreen(_ rig: Rig) async throws -> (header: Task<Void, Never>, screen: Task<Void, Never>) {
    await rig.model.load()
    await rig.progress.gate.hold()
    let live = try #require(rig.model.overviewLive)
    let header = Task { _ = await live.progress.load(isOwner: true) }
    await rig.progress.gate.arrived(1)
    let screen = Task { await rig.model.loadProgress() }
    for _ in 0..<20 { await Task.yield() }
    return (header, screen)
  }

  @Test func nothingIsStampedBeforeTheHeadersReadSaysThereIsNoTripProgress() async throws {
    let rig = rig(allDone(["a"]))
    await rig.progress.fail(.unimplemented)
    let tasks = try await headerReadsThenScreen(rig)
    #expect(await rig.progress.completeDayCalls.isEmpty)
    await rig.progress.gate.open()
    await tasks.header.value
    await tasks.screen.value
    #expect(await rig.progress.completeDayCalls.isEmpty)
    #expect(await rig.progress.reads == 1)
  }

  @Test func theHeadersReadOutlivesTheHeaderAndTheHealFollowsIt() async throws {
    let rig = rig(allDone(["a"]))
    let tasks = try await headerReadsThenScreen(rig)
    tasks.header.cancel()
    #expect(await rig.progress.completeDayCalls.isEmpty)
    await rig.progress.gate.open()
    await tasks.header.value
    await tasks.screen.value
    #expect(await rig.progress.reads == 1)
    #expect(await rig.progress.completeDayCalls == ["d1"])
  }

  @Test func aScreenCoveredWhileItWaitsOnTheHeadersReadHealsOnReturn() async throws {
    let rig = rig(allDone(["a"]))
    let tasks = try await headerReadsThenScreen(rig)
    tasks.screen.cancel()
    await rig.progress.gate.open()
    await tasks.screen.value
    #expect(await rig.progress.completeDayCalls.isEmpty)
    await rig.model.loadProgress()
    #expect(await rig.progress.completeDayCalls == ["d1"])
  }

  @Test func aFailedReadIsNoAnswerSoTheHealWaitsForOne() async throws {
    let rig = rig(allDone(["a"]))
    await rig.progress.fail(.unavailable)
    await rig.model.load()
    await rig.model.loadProgress()
    #expect(await rig.progress.completeDayCalls.isEmpty)
    await rig.progress.fail(nil)
    await rig.model.loadProgress()
    #expect(await rig.progress.completeDayCalls == ["d1"])
  }

  @Test func aHealThatStampedADayHasProgressReadAgain() async throws {
    // The stamp does not finish the trip, and may still have earned something.
    let stamped = rig(allDone(["a"]))
    await stamped.model.load()
    await stamped.model.loadProgress()
    #expect(await stamped.progress.completeDayCalls == ["d1"])
    await stamped.model.progress.load(isOwner: true)
    #expect(await stamped.progress.reads == 2)

    let refused = rig(allDone(["a"]))
    await refused.progress.refuseStamps()
    await refused.model.load()
    await refused.model.loadProgress()
    #expect(await refused.progress.completeDayCalls == ["d1"])
    await refused.model.progress.load(isOwner: true)
    #expect(await refused.progress.reads == 1, "nothing stamped, nothing new to read")
  }
}

/// The server's switch, as the app's own store has it.
@MainActor private final class Offer {
  private(set) var isOn = true

  nonisolated init() {}
  func end() { isOn = false }
}

/// GetTripProgress held at a gate, and the days the heal asked to stamp.
private actor FakeProgress {
  let gate = Gate()
  nonisolated let offer = Offer()
  private(set) var reads = 0
  private(set) var completeDayCalls: [String] = []
  private var failure: Code?
  private var refusesStamps = false

  func fail(_ code: Code?) { failure = code }
  func refuseStamps() { refusesStamps = true }

  nonisolated var client: TripProgressClient {
    TripProgressClient(
      get: { _ throws(TripRPCError) in try await self.read() },
      markSeen: { _, _ throws(TripRPCError) in Loci_Gamification_MarkSeenStopsResponse() },
      completeDay: { _, day throws(TripRPCError) in try await self.stamp(day) }
    )
  }

  /// A cancelled call fails, as the real one does.
  private func read() async throws(TripRPCError) -> Loci_Gamification_GetTripProgressResponse {
    reads += 1
    await gate.pass()
    if Task.isCancelled { throw TripRPCError(code: .canceled, message: "") }
    if let failure {
      if failure == .unimplemented { await offer.end() }
      throw TripRPCError(code: failure, message: "")
    }
    return Loci_Gamification_GetTripProgressResponse()
  }

  private func stamp(_ day: String) throws(TripRPCError) -> Loci_Gamification_CompleteTripDayResponse {
    completeDayCalls.append(day)
    if refusesStamps { throw TripRPCError(code: .unavailable, message: "") }
    return Loci_Gamification_CompleteTripDayResponse()
  }
}
