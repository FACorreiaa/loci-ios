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
  }

  private func rig(_ trip: Loci_Trip_TripDraft, opensOn tab: TripScreenModel.Tab? = nil, account: String = "me") -> Rig {
    let suite = UserDefaults(suiteName: "trip-screen-progress-\(UUID().uuidString)") ?? .standard
    let directions = FakeDirections()
    let server = FakeTripServer(trip)
    let marks = FakeMarks()
    let progress = FakeProgress()
    var environment = LiveDayEnvironment(
      loadTrip: { _ in trip },
      client: server.client,
      marks: marks.client,
      cache: RouteLegCache(directions: directions.closure, pacing: .init(limit: 10_000)),
      preferences: OriginStore(defaults: suite),
      outbox: StopMarkOutbox(defaults: suite),
      ledger: StopVisitLedger(defaults: suite),
      accountID: { account },
      location: .fixed(.denied, access: .denied),
      tripCache: LocalCache(root: FileManager.default.temporaryDirectory.appending(path: "trip-screen-progress-\(UUID().uuidString)"))
    )
    environment.tripProgress = { true }
    environment.refreshLists = {}
    environment.progress = progress.client
    let model = TripScreenModel(
      tripID: trip.id,
      opensOn: tab,
      environment: environment,
      highlights: TripEditHighlights(sleep: { try? await Task.sleep(for: $0) }),
      feedback: PointsFeedback()
    )
    return Rig(model: model, server: server, marks: marks, progress: progress)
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

  @Test func aTripEditedWhileTheScreenWasCoveredIsNotHealedFromTheOlderAnswer() async throws {
    // All seen, never stamped: the answer the heal would run on.
    let rig = rig(Fixtures.trip([Fixtures.day("d1", [Fixtures.stop("a", status: .done)])]))
    await rig.model.load()
    await rig.progress.gate.hold()
    let covered = Task { await rig.model.loadProgress() }
    await rig.progress.gate.arrived(1)
    covered.cancel()
    await rig.progress.gate.open()
    await covered.value

    // A stop nobody has walked joins the day meanwhile.
    await rig.server.editElsewhere { $0.days[0].stops.append(Fixtures.stop("b", north: 1)) }
    let store = try #require(rig.model.store)
    await store.reload()
    #expect(store.queue.server.version == 2)

    await rig.model.load()
    await rig.model.loadProgress()
    #expect(await rig.progress.completeDayCalls.isEmpty)
    #expect(await rig.progress.reads == 2, "progress is still read on return")
  }
}

/// GetTripProgress held at a gate, and the days the heal asked to stamp.
private actor FakeProgress {
  let gate = Gate()
  private(set) var reads = 0
  private(set) var completeDayCalls: [String] = []

  nonisolated var client: TripProgressClient {
    TripProgressClient(
      get: { _ throws(TripRPCError) in try await self.read() },
      markSeen: { _, _ throws(TripRPCError) in Loci_Gamification_MarkSeenStopsResponse() },
      completeDay: { _, day, _ throws(TripRPCError) in await self.stamp(day) }
    )
  }

  /// A cancelled call fails, as the real one does.
  private func read() async throws(TripRPCError) -> Loci_Gamification_GetTripProgressResponse {
    reads += 1
    await gate.pass()
    if Task.isCancelled { throw TripRPCError(code: .canceled, message: "") }
    return Loci_Gamification_GetTripProgressResponse()
  }

  private func stamp(_ day: String) -> Loci_Gamification_CompleteTripDayResponse {
    completeDayCalls.append(day)
    return Loci_Gamification_CompleteTripDayResponse()
  }
}
