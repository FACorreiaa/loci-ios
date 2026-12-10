import Connect
import CoreLocation
import Foundation
import LociConnectProto
import Testing

@testable import loci

/// SuggestStopOrder in the test's hands: it keeps what it was asked and
/// answers from a script.
actor FakeOrders {
  private(set) var requests: [Loci_Trip_SuggestStopOrderRequest] = []
  private var answers: [Result<Loci_Trip_SuggestStopOrderResponse, TripRPCError>] = []

  func answer(_ order: [String], before: Double = 3000, after: Double = 1600) {
    var response = Loci_Trip_SuggestStopOrderResponse()
    response.orderedIds = order
    response.beforeMeters = before
    response.afterMeters = after
    answers.append(.success(response))
  }

  func fail(_ error: TripRPCError) { answers.append(.failure(error)) }

  nonisolated var client: StopOrderClient {
    StopOrderClient { request throws(TripRPCError) in try await self.suggest(request) }
  }

  private func suggest(_ request: Loci_Trip_SuggestStopOrderRequest) throws(TripRPCError) -> Loci_Trip_SuggestStopOrderResponse {
    requests.append(request)
    guard !answers.isEmpty else { throw TripRPCError(code: .invalidArgument, message: "no answer scripted") }
    return try answers.removeFirst().get()
  }
}

// MARK: - What Best order sends

struct StopOrderRequestTests {
  private typealias Fixtures = LiveDayFixtures

  private func stops(_ trip: Loci_Trip_TripDraft) -> [LiveStop] { LiveDayModel(trip: trip, dayID: "d1")?.stops ?? [] }

  private func origin(_ choice: OriginChoice, at north: Double, stopID: String? = nil) -> ResolvedOrigin {
    let lat = Fixtures.baixa.latitude + north / 100
    return ResolvedOrigin(choice: choice, name: "Start", latitude: lat, longitude: Fixtures.baixa.longitude, isExplicit: true, fallback: nil)
  }

  @Test func theWholeDayGoesInItsOrderAndOnlyFreeOpenStopsMayMove() throws {
    var timed = Fixtures.stop("t", north: 4)
    timed.startMinute = 600
    var locked = Fixtures.stop("l", north: 5)
    locked.locked = true
    let trip = Fixtures.trip([
      Fixtures.day(
        "d1",
        [
          Fixtures.stop("a", north: 0),
          Fixtures.stop("done", north: 1, status: .done),
          Fixtures.stop("b", north: 2),
          Fixtures.stop("nowhere", north: nil),
          Fixtures.stop("skipped", north: 3, status: .skipped),
          timed,
          locked,
          Fixtures.stop("c", north: 6),
        ]
      ),
    ])

    let request = try #require(StopOrder.request(stops: stops(trip), origin: origin(.hotel, at: -1)))

    #expect(request.points.map(\.id) == ["a", "done", "b", "nowhere", "skipped", "t", "l", "c"])
    #expect(request.points.map(\.fixed) == [false, true, false, true, true, true, true, false])
    // Passed by on the route: no position, so they add no distance.
    #expect(request.points.map(\.hasPosition) == [true, false, true, false, false, true, true, true])
    #expect(request.hasOrigin)
    #expect(abs(request.origin.latitude - (Fixtures.baixa.latitude - 0.01)) < 1e-9)
    #expect(!request.hasEnd)
  }

  @Test func theStopTheRouteStartsAtIsPassedBy() throws {
    let trip = Fixtures.trip(stops: ["a", "b", "c"])
    let start = ResolvedOrigin(
      choice: .stop(id: "a"),
      name: "A",
      latitude: Fixtures.baixa.latitude,
      longitude: Fixtures.baixa.longitude,
      isExplicit: true,
      fallback: nil
    )

    let request = try #require(StopOrder.request(stops: stops(trip), origin: start))

    #expect(request.points.map(\.fixed) == [true, false, false])
    #expect(!request.points[0].hasPosition)
  }

  @Test func nothingIsAskedWithoutTwoStopsFreeToMove() {
    var trip = Fixtures.trip(stops: ["a", "b", "c"])
    trip.days[0].stops[1].locked = true
    trip.days[0].stops[2].status = .done
    #expect(StopOrder.request(stops: stops(trip), origin: origin(.hotel, at: -1)) == nil)
  }

  @Test func aDayLongerThanTheServerTakesIsNotAsked() {
    let ids = (0...StopOrder.maxPoints).map { "s\($0)" }
    #expect(StopOrder.request(stops: stops(Fixtures.trip(stops: ids)), origin: nil) == nil)
    #expect(StopOrder.request(stops: stops(Fixtures.trip(stops: Array(ids.dropLast()))), origin: nil) != nil)
  }

  @Test func aStopOnItsWayToTheServerHoldsTheQuestionBack() {
    #expect(StopOrder.request(stops: stops(Fixtures.trip(stops: ["a", "b", "adding-1"])), origin: nil) == nil)
  }

  @Test func theSameOrderBackIsNoSuggestion() throws {
    let request = try #require(StopOrder.request(stops: stops(Fixtures.trip(stops: ["a", "b", "c"])), origin: nil))
    var same = Loci_Trip_SuggestStopOrderResponse()
    same.orderedIds = ["a", "b", "c"]
    same.beforeMeters = 2200
    same.afterMeters = 2200
    #expect(OrderSuggestion(dayID: "d1", request: request, response: same) == nil)

    var shorter = same
    shorter.orderedIds = ["a", "c", "b"]
    shorter.afterMeters = 800
    let suggestion = try #require(OrderSuggestion(dayID: "d1", request: request, response: shorter))
    #expect(suggestion.savedMeters == 1400)
    #expect(LiveOrderSuggestionCard.headline(suggestion) == "About \(LiveDayFormat.distance(1400)) shorter")

    var wrong = shorter
    wrong.orderedIds = ["a", "c", "x"]
    #expect(OrderSuggestion(dayID: "d1", request: request, response: wrong) == nil)
  }
}

// MARK: - Locks and whole orders in the queue

@MainActor struct ReorderQueueLockTests {
  private typealias Fixtures = LiveDayFixtures
  private typealias Support = LiveDayTestSupport

  private func settled(_ queue: ReorderQueue) async -> Bool {
    await Support.eventually { !queue.hasUnsaved }
  }

  @Test func aLockShowsAtOnceAndIsSavedWithTheVersion() async {
    let server = FakeTripServer(Fixtures.trip(stops: ["a", "b", "c"]))
    let queue = ReorderQueue(trip: Fixtures.trip(stops: ["a", "b", "c"]), client: server.client, delay: { _ in })

    queue.lock(stopID: "b", locked: true)
    #expect(TripOrder.isLocked("b", in: queue.trip) == true)

    #expect(await settled(queue))
    #expect(await server.saveCalls == ["lock:b:true:v1"])
    #expect(TripOrder.isLocked("b", in: queue.server) == true)
    #expect(queue.server.version == 2)

    // Asking for what is already so sends nothing.
    queue.lock(stopID: "b", locked: true)
    #expect(!queue.hasUnsaved)
  }

  @Test func aLockWaitsForTheDropsMadeBeforeIt() async {
    let delay = ManualDelay()
    let server = FakeTripServer(Fixtures.trip(stops: ["a", "b", "c"]))
    let queue = ReorderQueue(trip: Fixtures.trip(stops: ["a", "b", "c"]), client: server.client, delay: delay.closure)

    queue.drop(stopID: "a", toIndex: 2, dayID: "d1")
    queue.lock(stopID: "c", locked: true)

    #expect(await settled(queue))
    #expect(await server.saveCalls == ["reorder:d1:b,c,a:v1", "lock:c:true:v2"])
  }

  @Test func aLockAgainstATripChangedElsewhereIsSentOnceMore() async {
    let trip = Fixtures.trip(stops: ["a", "b", "c"])
    let server = FakeTripServer(trip)
    await server.editElsewhere { $0.title = "Renamed" }
    let queue = ReorderQueue(trip: trip, client: server.client, delay: { _ in })

    queue.lock(stopID: "a", locked: true)

    #expect(await settled(queue))
    #expect(await server.saveCalls == ["lock:a:true:v1", "lock:a:true:v2"])
    #expect(TripOrder.isLocked("a", in: queue.trip) == true)
    #expect(queue.notice == nil)
  }

  @Test func aLockOnAStopRemovedElsewhereEndsQuietly() async {
    let trip = Fixtures.trip(stops: ["a", "b", "c"])
    let server = FakeTripServer(trip)
    await server.editElsewhere { $0 = TripOrder.removing("b", from: $0) }
    let queue = ReorderQueue(trip: trip, client: server.client, delay: { _ in })

    queue.lock(stopID: "b", locked: true)

    #expect(await settled(queue))
    #expect(await server.saveCalls == ["lock:b:true:v1"])
    #expect(Fixtures.order(queue.trip) == ["a", "c"])
    #expect(queue.notice == nil)
  }

  @Test func aServerWithoutLocksTakesTheLockBackAndSaysSo() async {
    let trip = Fixtures.trip(stops: ["a", "b"])
    let server = FakeTripServer(trip)
    await server.failNextSaves([TripRPCError(code: .unimplemented, message: "")])
    let queue = ReorderQueue(trip: trip, client: server.client, delay: { _ in })
    var told = false
    queue.onUnimplemented = { told = true }

    queue.lock(stopID: "a", locked: true)

    #expect(await settled(queue))
    #expect(TripOrder.isLocked("a", in: queue.trip) == false)
    #expect(queue.notice == ReorderQueue.lockFailedNotice)
    #expect(told)
    // Nothing was tried again: a conflict replay would read the trip first.
    #expect(await server.log == ["lock:a:true:v1"])
  }

  @Test func aWholeOrderAndTheDropsAfterItAreOneSave() async {
    let delay = ManualDelay()
    let server = FakeTripServer(Fixtures.trip(stops: ["a", "b", "c", "d"]))
    let queue = ReorderQueue(trip: Fixtures.trip(stops: ["a", "b", "c", "d"]), client: server.client, delay: delay.closure)

    queue.reorder(dayID: "d1", wanted: ["d", "c", "b", "a"])
    #expect(Fixtures.order(queue.trip) == ["d", "c", "b", "a"])
    queue.drop(stopID: "a", toIndex: 0, dayID: "d1")
    #expect(Fixtures.order(queue.trip) == ["a", "d", "c", "b"])

    await delay.fire(afterAsks: 2)
    #expect(await settled(queue))
    #expect(await server.saveCalls == ["reorder:d1:a,d,c,b:v1"])
  }

  @Test func anOrderThatIsNotTheDaysStopsIsIgnored() {
    let queue = ReorderQueue(trip: Fixtures.trip(stops: ["a", "b", "c"]), client: FakeTripServer(Fixtures.trip(stops: [])).client)
    queue.reorder(dayID: "d1", wanted: ["c", "b"])
    queue.reorder(dayID: "d1", wanted: ["c", "b", "x"])
    queue.reorder(dayID: "d1", wanted: ["a", "b", "c"])
    queue.reorder(dayID: "d9", wanted: ["c", "b", "a"])
    #expect(!queue.hasUnsaved)
  }
}

// MARK: - The store: lock, Best order, a held point

@MainActor @Suite(.serialized) struct LiveDayOrderTests {
  private typealias Fixtures = LiveDayFixtures
  private typealias Support = LiveDayTestSupport

  private struct Rig {
    let store: LiveDayStore
    let server: FakeTripServer
    let orders: FakeOrders
    let capability: StopOrderCapability
  }

  private func rig(_ trip: Loci_Trip_TripDraft, support: StopOrderSupport = .new) -> Rig {
    let suite = UserDefaults(suiteName: "live-day-order-\(UUID().uuidString)") ?? .standard
    let server = FakeTripServer(trip)
    let orders = FakeOrders()
    let capability = StopOrderCapability()
    capability.set(support)
    let directions = FakeDirections()
    let clock = FakeClock()
    let store = LiveDayStore(
      trip: trip,
      dayID: "d1",
      client: server.client,
      marks: FakeMarks().client,
      cache: RouteLegCache(directions: directions.closure, pacing: .init(limit: 10_000), now: { clock.now() }, sleep: { clock.sleep($0) }),
      preferences: OriginStore(defaults: suite),
      outbox: StopMarkOutbox(defaults: suite),
      ledger: StopVisitLedger(defaults: suite),
      orders: orders.client,
      capability: capability,
      accountID: { "me" },
      delay: { _ in },
      pause: ManualDelay().closure,
      now: { clock.now() }
    )
    // No location: the route starts at the hotel.
    store.updateLocation(.denied)
    return Rig(store: store, server: server, orders: orders, capability: capability)
  }

  /// a, b, c, d, with a hotel south of a.
  private func trip() -> Loci_Trip_TripDraft {
    var trip = Fixtures.trip(stops: ["a", "b", "c", "d"])
    trip.stays = [Fixtures.stay(city: "Lisbon", north: -1)]
    return trip
  }

  @Test func bestOrderShowsTheSavingAndTakingItIsOneReorder() async throws {
    let rig = rig(trip())
    #expect(rig.store.canSuggestOrder)
    await rig.orders.answer(["b", "a", "d", "c"], before: 4000, after: 2600)

    await rig.store.suggestOrder()

    let suggestion = try #require(rig.store.suggestion)
    #expect(suggestion.order == ["b", "a", "d", "c"])
    #expect(suggestion.savedMeters == 1400)
    // Nothing changed yet.
    #expect(rig.store.stops.map(\.id) == ["a", "b", "c", "d"])
    #expect(await rig.server.saveCalls.isEmpty)
    let asked = await rig.orders.requests
    #expect(asked.count == 1)
    #expect(asked.first?.points.map(\.id) == ["a", "b", "c", "d"])
    #expect(asked.first?.hasOrigin == true)

    rig.store.acceptSuggestion()

    #expect(rig.store.suggestion == nil)
    #expect(rig.store.stops.map(\.id) == ["b", "a", "d", "c"])
    #expect(await Support.eventually { await rig.server.saveCalls == ["reorder:d1:b,a,d,c:v1"] })
  }

  @Test func theSameOrderBackSaysSoAndOffersNothing() async {
    let rig = rig(trip())
    await rig.orders.answer(["a", "b", "c", "d"], before: 3000, after: 3000)

    await rig.store.suggestOrder()

    #expect(rig.store.suggestion == nil)
    #expect(rig.store.notice == LiveDayStore.noBetterOrderNotice)
  }

  @Test func aSuggestionGoesStaleWhenTheDayChanges() async throws {
    let rig = rig(trip())
    await rig.orders.answer(["b", "a", "d", "c"])
    await rig.store.suggestOrder()
    #expect(rig.store.suggestion != nil)

    // A lock is a change the suggestion did not know about.
    rig.store.setLocked("c", true)
    #expect(rig.store.suggestion == nil)
    #expect(await Support.eventually { await rig.server.saveCalls == ["lock:c:true:v1"] })
    // Settled, it does not come back: it was asked for another day.
    #expect(await Support.eventually { !rig.store.queue.hasUnsaved })
    #expect(rig.store.suggestion == nil)

    rig.store.acceptSuggestion()
    #expect(await rig.server.saveCalls == ["lock:c:true:v1"])
  }

  @Test func aTickAlsoMakesItStale() async {
    let rig = rig(trip())
    await rig.orders.answer(["b", "a", "d", "c"])
    await rig.store.suggestOrder()
    #expect(rig.store.suggestion != nil)

    await rig.store.mark(stopID: "a", .done)

    #expect(rig.store.suggestion == nil)
  }

  @Test func lockAndBestOrderWaitForTheServerToSayItHasThem() async {
    for support in [StopOrderSupport.unknown, .old] {
      let rig = rig(trip(), support: support)
      #expect(!rig.store.canLock)
      #expect(!rig.store.canSuggestOrder)
      rig.store.setLocked("a", true)
      await rig.store.suggestOrder()
      #expect(!rig.store.queue.hasUnsaved)
      #expect(await rig.orders.requests.isEmpty)
    }
  }

  @Test func anUnknownCallHidesBestOrder() async {
    let rig = rig(trip())
    await rig.orders.fail(TripRPCError(code: .unimplemented, message: ""))

    await rig.store.suggestOrder()

    #expect(rig.capability.support == .old)
    #expect(!rig.store.canSuggestOrder)
    #expect(rig.store.notice == LiveDayStore.suggestFailedNotice)
  }

  @Test func aViewerIsOfferedNeither() {
    var trip = trip()
    trip.owner.id = "someone-else"
    trip.viewerRole = .viewer
    let rig = rig(trip)
    #expect(!rig.store.canLock)
    #expect(!rig.store.canSuggestOrder)
  }

  @Test func aHeldPointJoinsTheEndOfTheDayWithItsName() async {
    let rig = rig(trip())

    rig.store.addPoint(name: "  Rooftop bar ", latitude: 38.72, longitude: -9.15)
    rig.store.addPoint(name: " ", latitude: 38.73, longitude: -9.16)

    let added = rig.store.stops.suffix(2)
    #expect(added.map(\.name) == ["Rooftop bar", LiveDayStore.pointName])
    #expect(added.first?.coordinate?.latitude == 38.72)
    #expect(added.first?.coordinate?.longitude == -9.15)
    #expect(await Support.eventually { await rig.server.saveCalls.count == 2 })
    #expect(await rig.server.saveCalls.first == "add:Rooftop bar()->d1@end:v1")
    let sent = await rig.server.trip.days[0].stops.first { $0.name == "Rooftop bar" }
    #expect(sent?.hasLatitude == true)
    #expect(sent?.hasLongitude == true)
    #expect(sent?.poiID.isEmpty == true)
  }
}

// MARK: - Asking the server what it has

@MainActor struct StopOrderCapabilityTests {
  private func probe(_ error: TripRPCError?) async -> StopOrderSupport {
    let capability = StopOrderCapability()
    let client = StopOrderClient { request throws(TripRPCError) in
      #expect(request.points.isEmpty)
      if let error { throw error }
      return Loci_Trip_SuggestStopOrderResponse()
    }
    await capability.refresh(using: client)
    return capability.support
  }

  @Test func anEmptyQuestionTellsOldFromNew() async {
    #expect(await probe(TripRPCError(code: .invalidArgument, message: "")) == .new)
    #expect(await probe(TripRPCError(code: .unimplemented, message: "")) == .old)
    // Offline, or signed out after all: no answer yet.
    #expect(await probe(TripRPCError(code: .unavailable, message: "")) == .unknown)
    #expect(await probe(TripRPCError(code: .unauthenticated, message: "")) == .unknown)
  }

  @Test func onceNewItIsNotAskedAgain() async {
    let capability = StopOrderCapability()
    capability.set(.new)
    await capability.refresh(using: StopOrderClient { _ throws(TripRPCError) in
      Issue.record("asked again")
      throw TripRPCError(code: .unimplemented, message: "")
    })
    #expect(capability.support == .new)
  }
}
