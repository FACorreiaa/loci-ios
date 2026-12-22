import Connect
import CoreLocation
import Foundation
import LociConnectProto
import Observation
import Testing

@testable import loci

/// A leftovers walk always has a way to end, whatever happens to its stops while no screen shows it.
@MainActor @Suite(.serialized) struct LeftoversWalkEndTests {
  private typealias Trips = LeftoverRig

  /// A fix a long way from every stop.
  private var elsewhere: CLLocation {
    CLLocation(
      coordinate: CLLocationCoordinate2D(latitude: 38.7000, longitude: -9.1400),
      altitude: 0,
      horizontalAccuracy: 5,
      verticalAccuracy: 5,
      timestamp: Date()
    )
  }

  /// The places visits were filed for.
  private final class Visits {
    var names: [String] = []
  }

  private func visits(of rig: LeftoverRig) -> Visits {
    let visits = Visits()
    rig.stopWalk.reportVisit = { visit, _ in visits.names.append(visit.poiName) }
    return visits
  }

  @Test func theLastLeftoverTickedElsewhereEndsTheWalkOnTheNextFix() async throws {
    let rig = LeftoverRig(Trips.iberia(lisbon: [.done, .open]))
    try await rig.startWalking()
    await rig.store.markAnywhere(stopID: "b", .done)
    #expect(rig.stopWalk.phase == .walking)
    await rig.stopWalk.ingest(elsewhere)
    #expect(rig.stopWalk.phase == .done)
  }

  @Test func aLeftoverTickedElsewhereIsWalkedPast() async throws {
    let rig = LeftoverRig(Trips.iberia())
    try await rig.startWalking()
    #expect(rig.current == "b")
    await rig.store.markAnywhere(stopID: "b", .done)
    await rig.stopWalk.ingest(elsewhere)
    // It was skipped when the walk opened and is shown open, so it is not settled.
    #expect(rig.current == "c")
    await rig.stopWalk.ingest(elsewhere)
    #expect(rig.current == "c")
    #expect(rig.stopWalk.phase == .walking)
  }

  @Test func aQuestionAboutAStopTickedElsewhereIsDroppedAndFilesNothing() async throws {
    let rig = LeftoverRig(Trips.iberia())
    let visits = visits(of: rig)
    try await rig.startWalking()
    try await rig.arrive(at: "b")
    #expect(rig.stopWalk.offer == "b")
    await rig.store.markAnywhere(stopID: "b", .done)
    await rig.stopWalk.ingest(elsewhere)
    #expect(rig.stopWalk.offer == nil)
    #expect(rig.stopWalk.phase == .arrived)
    #expect(rig.stopWalk.upcoming == 1)
    #expect(visits.names.isEmpty)
  }

  @Test func aQuestionAboutTheLastStopTickedElsewhereEndsTheWalk() async throws {
    let rig = LeftoverRig(Trips.iberia(lisbon: [.done, .open]))
    let visits = visits(of: rig)
    try await rig.startWalking()
    try await rig.arrive(at: "b")
    await rig.store.markAnywhere(stopID: "b", .done)
    await rig.stopWalk.ingest(elsewhere)
    #expect(rig.stopWalk.phase == .done)
    #expect(visits.names.isEmpty)
  }

  @Test func aQuestionAboutAStopSkippedElsewhereStays() async throws {
    let rig = LeftoverRig(Trips.iberia())
    try await rig.startWalking()
    try await rig.arrive(at: "b")
    await rig.store.markAnywhere(stopID: "b", .skipped)
    await rig.stopWalk.ingest(elsewhere)
    #expect(rig.stopWalk.offer == "b")
  }

  /// Chosen in the list of stops, a stop already seen is walked to, not past.
  @Test func aSeenStopChosenFromTheListIsWalkedTo() async throws {
    let rig = LeftoverRig(Trips.iberia())
    try await rig.startWalking()
    try await rig.arrive(at: "b")
    await rig.stopWalk.answer(done: true)
    await rig.stopWalk.walkToNext()
    #expect(rig.current == "c")
    await rig.stopWalk.ingest(elsewhere)
    await rig.stopWalk.jump(to: 0)
    await rig.stopWalk.ingest(elsewhere)
    #expect(rig.current == "b")
    #expect(rig.stopWalk.phase == .walking)
  }

  @Test func aDayWalkStillHeadsForAStopTickedElsewhere() async throws {
    let rig = LeftoverRig(Trips.iberia(lisbon: [.done, .open]))
    try await rig.startDayWalk()
    #expect(rig.current == "b")
    await rig.store.markAnywhere(stopID: "b", .done)
    await rig.stopWalk.ingest(elsewhere)
    #expect(rig.current == "b")
    #expect(rig.stopWalk.phase == .walking)
  }
}

/// Pick up from the trip screen: the way back to a running walk, and the trip it opens on.
@MainActor @Suite(.serialized) struct PickUpTests {
  private typealias Trips = LeftoverRig

  /// The server's switch.
  @MainActor private final class Switch {
    var isOn = true

    nonisolated init() {}
  }

  /// Set from the observation's callback, on the main thread.
  private nonisolated final class Redraw: @unchecked Sendable {
    var isAsked = false
  }

  /// SuggestStopOrder: the last stop first.
  private actor Orders {
    private(set) var asked: [[String]] = []

    nonisolated var client: StopOrderClient {
      StopOrderClient { request throws(TripRPCError) in await self.answer(request) }
    }

    private func answer(_ request: Loci_Trip_SuggestStopOrderRequest) -> Loci_Trip_SuggestStopOrderResponse {
      asked.append(request.points.map(\.id))
      var response = Loci_Trip_SuggestStopOrderResponse()
      response.orderedIds = request.points.map(\.id).reversed()
      return response
    }
  }

  private actor Heals {
    private(set) var days: [String] = []

    func stamp(_ day: String) { days.append(day) }
  }

  private struct Rig {
    let model: TripScreenModel
    let server: FakeTripServer
    let orders: Orders
    let offer: Switch
    let walk: StopWalk
    let load: Gate
    let gets: Gate
    let cache: LocalCache
    let heals: Heals
  }

  private func rig(_ trip: Loci_Trip_TripDraft, walk: StopWalk? = nil) -> Rig {
    let suite = UserDefaults(suiteName: "pick-up-\(UUID().uuidString)") ?? .standard
    let server = FakeTripServer(trip)
    let (orders, offer, load, gets, heals) = (Orders(), Switch(), Gate(), Gate(), Heals())
    let cache = LocalCache(root: FileManager.default.temporaryDirectory.appending(path: "pick-up-\(UUID().uuidString)"))
    let capability = StopOrderCapability()
    capability.set(.new)
    var client = server.client
    let get = client.trip
    client.trip = { id throws(TripRPCError) in
      await gets.pass()
      // A cancelled call fails, as the real one does.
      if Task.isCancelled { throw TripRPCError(code: .canceled, message: "") }
      return try await get(id)
    }
    var environment = LiveDayEnvironment(
      loadTrip: { _ in
        await load.pass()
        // A cancelled call fails, as the real one does.
        try Task.checkCancellation()
        return await server.trip
      },
      client: client,
      marks: FakeMarks().client,
      cache: RouteLegCache(directions: FakeDirections().closure, pacing: .init(limit: 10_000)),
      preferences: OriginStore(defaults: suite),
      outbox: StopMarkOutbox(defaults: suite),
      ledger: StopVisitLedger(defaults: suite),
      orders: orders.client,
      capability: capability,
      accountID: { "me" },
      location: .fixed(.denied, access: .denied),
      tripCache: cache
    )
    environment.tripProgress = { offer.isOn }
    environment.refreshLists = {}
    environment.progress = TripProgressClient(
      get: { _ throws(TripRPCError) in Loci_Gamification_GetTripProgressResponse() },
      markSeen: { _, _ throws(TripRPCError) in Loci_Gamification_MarkSeenStopsResponse() },
      completeDay: { _, day throws(TripRPCError) in
        await heals.stamp(day)
        return Loci_Gamification_CompleteTripDayResponse()
      }
    )
    let navigator = WalkNavigator(directions: { from, to in
      WalkNavigator.Leg(coordinates: [from, to], meters: WalkingRoute.distance(from, to), expectedTravelTime: 120)
    })
    let walk = walk ?? StopWalk(navigator: navigator, live: false, sessions: WalkSessionStore(defaults: suite))
    let model = TripScreenModel(
      tripID: trip.id,
      opensOn: .overview,
      environment: environment,
      highlights: TripEditHighlights(sleep: { try? await Task.sleep(for: $0) }),
      feedback: PointsFeedback(),
      resumeLeftCity: { _ in nil },
      stopWalk: walk
    )
    return Rig(model: model, server: server, orders: orders, offer: offer, walk: walk, load: load, gets: gets, cache: cache, heals: heals)
  }

  /// What the screen does with the route: the walk opened, after a fresh trip when it asks for one.
  private func open(_ rig: Rig, pause: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }) async throws -> LeftoverWalk {
    let route = try #require(rig.model.leftovers)
    let store = try #require(rig.model.store)
    let walk = LeftoverWalk(store: store, fix: { LiveDayFixtures.baixa }, accountID: { "me" }, pause: pause)
    let model = rig.model
    await walk.show(city: route.city, on: rig.walk, refresh: route.readsTrip ? { await model.readTripAgain() } : nil)
    return walk
  }

  private func header(_ rig: Rig) throws -> TripProgressHeaderModel {
    let live = try #require(rig.model.overviewLive)
    return TripProgressHeaderModel(
      trip: live.trip(),
      statusOf: live.status,
      earned: [],
      isOwner: true,
      progressOn: live.progressOn(),
      canPickUp: live.onPickUp != nil,
      isPickedUp: live.isPickedUp(),
      now: Date(),
      timeZone: .gmt
    )
  }

  // MARK: The way back

  @Test func theButtonStaysWhileTheWalkRunsAndGoesWhenItEnds() async throws {
    let rig = rig(Trips.iberia(lisbon: [.done, .open], porto: [.done, .done]))
    await rig.model.load()
    rig.model.pickUp()
    let walk = try await open(rig)
    guard case .ready(let day) = walk.phase else { throw CancellationError() }
    await rig.walk.start(day, from: LiveDayFixtures.baixa, ticks: walk.ticks)
    rig.model.leftovers = nil

    await rig.model.store?.markAnywhere(stopID: "b", .done)
    #expect(try header(rig).offersPickUp, "nothing left, and the walk still runs")
    rig.offer.isOn = false
    let off = try header(rig)
    #expect(off.offersPickUp)
    #expect(off.line == nil && off.stamp == nil)

    // It goes back to that walk.
    let press = try #require(rig.model.overviewLive?.onPickUp)
    press()
    let route = try #require(rig.model.leftovers)
    let store = try #require(rig.model.store)
    #expect(LeftoverWalk.underWay(on: rig.walk, store: store, city: route.city, returnsOnly: route.returnsOnly) === walk)

    // The header is drawn again as the walk ends: nothing is read.
    let drawnAgain = Redraw()
    withObservationTracking {
      _ = try? header(rig)
    } onChange: {
      drawnAgain.isAsked = true
    }
    await rig.walk.end()
    #expect(drawnAgain.isAsked)
    #expect(await rig.server.log.isEmpty)
    #expect(try !header(rig).offersPickUp)
    #expect(rig.model.overviewLive?.onPickUp == nil)
  }

  @Test func theWayBackFromTheTripOpenedAgainOpensNoNewWalk() async throws {
    let first = LeftoverRig(Trips.iberia(lisbon: [.done, .open], porto: [.done, .done]))
    try await first.startWalking()
    // The trip opened anew, with the switch off: only the running walk may be gone back to.
    let rig = rig(Trips.iberia(), walk: first.stopWalk)
    rig.offer.isOn = false
    await rig.model.load()
    rig.model.pickUp()
    let route = try #require(rig.model.leftovers)
    #expect(route.returnsOnly)
    let store = try #require(rig.model.store)
    #expect(LeftoverWalk.underWay(on: rig.walk, store: store, city: nil, returnsOnly: true) === first.walk)

    // With stops left and the switch on, a new walk opens on this screen's own trip.
    rig.model.leftovers = nil
    rig.offer.isOn = true
    rig.model.pickUp()
    #expect(rig.model.leftovers?.returnsOnly == false)
  }

  @Test func aDayWalkOrAnotherTripsWalkKeepsNoButton() async throws {
    let day = LeftoverRig(Trips.iberia())
    try await day.startDayWalk()
    let other = LeftoverRig(Trips.iberia(id: "t2"))
    try await other.startWalking()
    for walk in [day.stopWalk, other.stopWalk] {
      let seen = rig(Trips.iberia(lisbon: [.done], porto: [.done]), walk: walk)
      await seen.model.load()
      #expect(try !header(seen).offersPickUp)
      let off = rig(Trips.iberia(), walk: walk)
      off.offer.isOn = false
      await off.model.load()
      #expect(try header(off).isEmpty)
      #expect(off.model.overviewLive?.onPickUp == nil)
    }
  }

  // MARK: The first read cut off

  /// The phone's copy in hand, the server's still on its way, and b seen on the web since.
  private func reading(_ rig: Rig, copy: Loci_Trip_TripDraft) async throws -> Task<Void, Never> {
    try await rig.cache.put(copy, kind: .trip, id: copy.id)
    await rig.server.change { $0.days[0].stops[1].status = .done }
    await rig.load.hold()
    let loading = Task { await rig.model.load() }
    await rig.load.arrived(1)
    return loading
  }

  private func cutOff(_ loading: Task<Void, Never>, _ rig: Rig) async {
    loading.cancel()
    await rig.load.open()
    await loading.value
  }

  @Test func aReadCutOffIsMadeAgainBeforeTheWalkOpens() async throws {
    let rig = rig(Trips.iberia())
    await cutOff(try await reading(rig, copy: Trips.iberia()), rig)
    rig.model.pickUp()
    let walk = try await open(rig)
    #expect(walk.stopIDs == ["f", "c"], "the server's order, without the stop seen on the web")
    #expect(await rig.orders.asked == [["c", "f"]])
    #expect(rig.model.store?.isOffline == false)

    // Read once: the next Pick up asks for nothing more.
    rig.model.leftovers = nil
    rig.model.pickUp()
    #expect(rig.model.leftovers?.readsTrip == false)
  }

  /// As it goes on the phone: the tap first, then the walk covers the screen, which ends its read.
  @Test func aReadCutOffByPickUpItselfDoesNotUndoTheFreshTrip() async throws {
    let rig = rig(Trips.iberia())
    let loading = try await reading(rig, copy: Trips.iberia())
    rig.model.pickUp()
    let walk = try await open(rig)
    await cutOff(loading, rig)
    #expect(walk.stopIDs == ["f", "c"])
    #expect(rig.model.store?.isOffline == false)
    #expect(rig.model.store?.status(ofStop: "b") == .done, "the phone's older copy is not put back")
  }

  @Test func withTheNetworkDownTheWalkOpensInTripOrder() async throws {
    let rig = rig(Trips.iberia())
    await rig.server.failNextGets([TripRPCError(code: .unavailable, message: "")])
    await cutOff(try await reading(rig, copy: Trips.iberia()), rig)
    rig.model.pickUp()
    let walk = try await open(rig)
    #expect(walk.stopIDs == ["b", "c", "f"])
    #expect(await rig.orders.asked.isEmpty)
    rig.model.leftovers = nil
    rig.model.pickUp()
    #expect(rig.model.leftovers?.readsTrip == true, "still unread")
  }

  /// Pick up first, with no network: `load()`, cut off, leaves the word on "offline" to the walk's read.
  @Test func aFailedReadByTheWalkLeavesTheStoreOffline() async throws {
    let rig = rig(Trips.iberia())
    await rig.server.failNextGets([TripRPCError(code: .unavailable, message: "")])
    let loading = try await reading(rig, copy: Trips.iberia())
    rig.model.pickUp()
    let walk = try await open(rig)
    await cutOff(loading, rig)
    #expect(rig.model.store?.isOffline == true)
    #expect(walk.stopIDs == ["b", "c", "f"], "in trip order")
    #expect(await rig.orders.asked.isEmpty)
  }

  /// The server's own no is not a want of network.
  @Test func aReadTheServerRefusesDoesNotSayOffline() async throws {
    let rig = rig(Trips.iberia())
    await rig.server.failNextGets([TripRPCError(code: .internalError, message: "")])
    let loading = try await reading(rig, copy: Trips.iberia())
    rig.model.pickUp()
    let walk = try await open(rig)
    await cutOff(loading, rig)
    #expect(rig.model.store?.isOffline == false)
    guard case .ready = walk.phase else { throw CancellationError() }
  }

  /// A slow read is given up on after the wait. That is the walk's doing, not the network's.
  @Test func aReadGivenUpOnDoesNotSayOffline() async throws {
    let rig = rig(Trips.iberia())
    let loading = try await reading(rig, copy: Trips.iberia())
    await rig.gets.hold()
    rig.model.pickUp()
    let gets = rig.gets
    let walk = try await open(rig, pause: { _ in
      await gets.arrived(1)
      try? await Task.sleep(for: .milliseconds(50))
    })
    await rig.gets.open()
    await cutOff(loading, rig)
    try await Task.sleep(for: .milliseconds(100))
    #expect(rig.model.store?.isOffline == false)
    #expect(walk.stopIDs == ["b", "c", "f"])
  }

  @Test func aReadThatHangsHoldsTheWalkNoLongerThanTheWait() async throws {
    let rig = rig(Trips.iberia())
    await cutOff(try await reading(rig, copy: Trips.iberia()), rig)
    await rig.gets.hold()
    rig.model.pickUp()
    let gets = rig.gets
    // The 3 s pass while the trip is being read.
    let walk = try await open(rig, pause: { _ in
      await gets.arrived(1)
      try? await Task.sleep(for: .milliseconds(50))
    })
    #expect(walk.stopIDs == ["b", "c", "f"])
    #expect(walk.startFix?.latitude == LiveDayFixtures.baixa.latitude, "the position was asked for meanwhile")
    await rig.gets.open()
  }

  @Test func aTripReadToTheEndOrRefusedIsNotReadAgain() async throws {
    let rig = rig(Trips.iberia())
    await rig.model.load()
    rig.model.pickUp()
    #expect(rig.model.leftovers?.readsTrip == false)
    _ = try await open(rig)
    #expect(await rig.server.log.isEmpty)
  }

  @Test func backFromTheWalkTheFinishHealRuns() async throws {
    // d1 is seen and never stamped; b was the last open stop of the phone's copy.
    let rig = rig(Trips.iberia(lisbon: [.done, .open], porto: [.done]))
    await cutOff(try await reading(rig, copy: Trips.iberia(lisbon: [.done, .open], porto: [.done])), rig)
    rig.model.pickUp()
    let walk = try await open(rig)
    #expect(walk.phase == .nothingLeft)
    rig.model.leftovers = nil
    // The screen's task runs again as it is shown.
    await rig.model.load()
    await rig.model.loadProgress()
    #expect(await Set(rig.heals.days) == ["d1", "d2"])
  }
}
