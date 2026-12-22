import Connect
import CoreLocation
import Foundation
import LociConnectProto
import Testing

@testable import loci

private let lisbon = LiveDayFixtures.baixa
private let portoPin = CLLocationCoordinate2D(latitude: 41.1579, longitude: -8.6291)

private func stop(_ id: String, north: Double, _ status: Loci_Trip_TripStopStatus = .open) -> Loci_Trip_TripStop {
  LiveDayFixtures.stop(id, north: north, status: status)
}

private func portoStop(_ id: String, placed: Bool = true) -> Loci_Trip_TripStop {
  var stop = LiveDayFixtures.stop(id, north: nil, status: .open)
  if placed {
    stop.latitude = portoPin.latitude
    stop.longitude = portoPin.longitude
  }
  return stop
}

/// Lisbon on days 1 and 3 (a done, b open, c skipped, f open), each stop about 1 km from the
/// last; Porto on day 2 (d placed, e with no position).
private func iberia(portoIsPlaced: Bool = true, version: Int64 = 1) -> Loci_Trip_TripDraft {
  var trip = LiveDayFixtures.trip(
    [
      LiveDayFixtures.day("d1", [stop("a", north: 1, .done), stop("b", north: 2), stop("c", north: 3, .skipped)], city: "Lisbon"),
      LiveDayFixtures.day("d2", [portoStop("d", placed: portoIsPlaced), portoStop("e", placed: false)], city: "Porto", number: 2),
      LiveDayFixtures.day("d3", [stop("f", north: 4)], city: "Lisbon", number: 3),
    ],
    version: version,
    city: ""
  )
  trip.title = "Iberia"
  return trip
}

/// The trip as an edit left it: a later version.
private func edited(_ trip: Loci_Trip_TripDraft, without gone: String? = nil, _ statuses: [String: Loci_Trip_TripStopStatus] = [:]) -> Loci_Trip_TripDraft {
  var trip = trip
  trip.version += 1
  for day in trip.days.indices {
    trip.days[day].stops.removeAll { $0.id == gone }
    for index in trip.days[day].stops.indices {
      if let status = statuses[trip.days[day].stops[index].id] { trip.days[day].stops[index].status = status }
    }
  }
  return trip
}

/// SuggestStopOrder with a script. The empty request that only asks whether the server has the
/// call is answered as a new server does, and counted apart.
private actor LeftoverOrders {
  private(set) var requests: [Loci_Trip_SuggestStopOrderRequest] = []
  private(set) var probes = 0
  /// Calls that got past the gate.
  private(set) var released = 0
  private var answer = ["f", "b", "c"]
  private var failure: TripRPCError?
  let gate = Gate()

  func fail(_ error: TripRPCError) { failure = error }

  nonisolated var client: StopOrderClient {
    StopOrderClient { request throws(TripRPCError) in try await self.suggest(request) }
  }

  private func suggest(_ request: Loci_Trip_SuggestStopOrderRequest) async throws(TripRPCError) -> Loci_Trip_SuggestStopOrderResponse {
    let isProbe = request.points.isEmpty
    if isProbe { probes += 1 } else { requests.append(request) }
    await gate.pass()
    released += 1
    if isProbe { throw TripRPCError(code: .invalidArgument, message: "two points at least") }
    if let failure { throw failure }
    var response = Loci_Trip_SuggestStopOrderResponse()
    response.orderedIds = answer
    return response
  }
}

/// Where the phone is. The first reading waits at the gate while it is held; later ones do not.
private actor FakePhone {
  private let here: CLLocationCoordinate2D?
  private(set) var reads = 0
  private(set) var released = 0
  let gate = Gate()

  init(_ here: CLLocationCoordinate2D?) { self.here = here }

  func fix() async -> CLLocationCoordinate2D? {
    reads += 1
    if reads == 1 { await gate.pass() }
    released += 1
    return here
  }
}

/// The 3 s wait. It never passes by itself: a test lets it, or `open` cancels it when it is done.
private actor FakeWait {
  private(set) var asked: [Duration] = []
  private var waiting: [CheckedContinuation<Void, Never>] = []
  private let begun = Gate()

  nonisolated var closure: @Sendable (Duration) async -> Void {
    { duration in
      await withTaskCancellationHandler {
        await self.wait(duration)
      } onCancel: {
        Task { await self.end() }
      }
    }
  }

  private func wait(_ duration: Duration) async {
    asked.append(duration)
    await begun.pass()
    guard !Task.isCancelled else { return }
    await withCheckedContinuation { waiting.append($0) }
  }

  private func end() {
    let held = waiting
    waiting = []
    held.forEach { $0.resume() }
  }

  /// The 3 s pass.
  func fire() async {
    await begun.arrived(1)
    // `wait` runs on this actor and parks in the turn after it said it had begun.
    while waiting.isEmpty { await Task.yield() }
    end()
  }
}

@MainActor private final class Account {
  var id = "me"
}

/// The places a visit was filed for.
@MainActor private final class Visits {
  var names: [String] = []
}

@MainActor private struct Rig {
  let walk: LeftoverWalk
  let store: LiveDayStore
  let server: FakeTripServer
  let marks: FakeMarks
  let orders: LeftoverOrders
  let capability: StopOrderCapability
  let phone: FakePhone
  let wait: FakeWait
  let account: Account
  let sessions: WalkSessionStore
  let stopWalk: StopWalk
  let visits = Visits()

  init(_ trip: Loci_Trip_TripDraft = iberia(), support: StopOrderSupport = .new, at here: CLLocationCoordinate2D? = lisbon) {
    let suite = UserDefaults(suiteName: "leftover-walk-\(UUID().uuidString)") ?? .standard
    let account = Account()
    let orders = LeftoverOrders()
    let capability = StopOrderCapability()
    capability.set(support)
    let server = FakeTripServer(trip)
    let marks = FakeMarks()
    let phone = FakePhone(here)
    let wait = FakeWait()
    let store = LiveDayStore(
      trip: trip,
      dayID: "d1",
      client: server.client,
      marks: marks.client,
      cache: RouteLegCache(directions: FakeDirections().closure, pacing: .init(limit: 10_000)),
      preferences: OriginStore(defaults: suite),
      outbox: StopMarkOutbox(defaults: suite),
      ledger: StopVisitLedger(defaults: suite),
      orders: orders.client,
      capability: capability,
      accountID: { account.id },
      delay: { _ in },
      pause: { _ in }
    )
    let sessions = WalkSessionStore(defaults: suite)
    self.store = store
    self.server = server
    self.marks = marks
    self.orders = orders
    self.capability = capability
    self.phone = phone
    self.wait = wait
    self.account = account
    self.sessions = sessions
    walk = LeftoverWalk(store: store, fix: { await phone.fix() }, accountID: { account.id }, pause: wait.closure)
    let navigator = WalkNavigator(directions: { from, to in
      WalkNavigator.Leg(coordinates: [from, to], meters: WalkingRoute.distance(from, to), expectedTravelTime: 120)
    })
    stopWalk = StopWalk(navigator: navigator, live: false, sessions: sessions)
    stopWalk.reportVisit = { [visits] visit, _ in visits.names.append(visit.poiName) }
  }

  var day: WalkDay? {
    guard case .ready(let day) = walk.phase else { return nil }
    return day
  }

  var current: String? { stopWalk.stops.indices.contains(stopWalk.index) ? stopWalk.stops[stopWalk.index].id : nil }

  /// Opens the leftovers and starts the Walk on them.
  func startWalking() async throws {
    await walk.open()
    let ticks = try #require(walk.ticks)
    await stopWalk.start(try #require(day), from: lisbon, ticks: ticks)
  }

  /// A plain walk on one day of the trip, with the day screen's ticks.
  func startDayWalk() async throws {
    let day = try #require(store.trip.days.first)
    await stopWalk.start(
      WalkDay.from(trip: store.trip, day: day),
      from: lisbon,
      ticks: WalkTicks(store: store, dayID: day.id, accountID: account.id)
    )
  }

  /// Taken out on the Day tab, which tells the walk nothing.
  func remove(_ id: String) throws {
    store.select(dayID: try #require(TripProgress.dayID(ofStop: id, in: store.trip)))
    store.remove(stopID: id)
  }

  /// Two accurate fixes on the stop's pin.
  func arrive(at id: String) async throws {
    let pin = try #require(stopWalk.stops.first { $0.id == id }).coordinate
    for _ in 0..<2 {
      await stopWalk.ingest(
        CLLocation(coordinate: pin, altitude: 0, horizontalAccuracy: 5, verticalAccuracy: 5, timestamp: Date())
      )
    }
  }
}

// MARK: - Opening

@MainActor @Suite(.serialized) struct LeftoverWalkTests {
  private let tripOrder = ["b", "c", "f"]
  private let serverOrder = ["f", "b", "c"]

  @Test func opensOnTheNearestCityInTheServersOrder() async throws {
    let rig = Rig()
    #expect(rig.walk.phase == .ordering)
    await rig.walk.open()
    #expect(rig.walk.cityKey == "lisbon")
    #expect(rig.walk.cityName == "Lisbon")
    #expect(rig.walk.stopIDs == serverOrder)
    #expect(rig.walk.startFix?.latitude == lisbon.latitude)
    let day = try #require(rig.day)
    #expect(day.id == "trip:t1:left:lisbon")
    #expect(day.stops.map(\.id) == serverOrder)
    let request = try #require(await rig.orders.requests.first)
    #expect(request.points.map(\.id) == tripOrder)
    #expect(request.points.allSatisfy { !$0.fixed })
    #expect(request.origin.latitude == lisbon.latitude)
    // One wait of 3 s for the fix and the order together.
    #expect(await rig.wait.asked == [.seconds(3)])
  }

  @Test func theCityUnderfootAndTheCityAskedFor() async {
    let near = Rig(at: portoPin)
    await near.walk.open()
    #expect(near.walk.cityKey == "porto")
    await near.walk.open(city: "lisbon")
    #expect(near.walk.cityKey == "lisbon")
    #expect(near.walk.stopIDs == serverOrder)
  }

  // Review Focus 3
  @Test func offlineOpensInTripOrderWithNoCall() async {
    let rig = Rig(support: .unknown)
    rig.store.setOffline(true)
    await rig.walk.open()
    #expect(rig.walk.stopIDs == tripOrder)
    #expect(rig.day?.stops.map(\.id) == tripOrder)
    #expect(await rig.orders.requests.isEmpty)
    #expect(await rig.orders.probes == 0)
  }

  @Test func aSlowOrderIsDroppedAfterTheWait() async {
    let rig = Rig()
    await rig.orders.gate.hold()
    let opened = Task { await rig.walk.open() }
    await rig.orders.gate.arrived(1)
    #expect(rig.walk.phase == .ordering)
    #expect(rig.walk.ticks == nil)
    await rig.wait.fire()
    await opened.value
    #expect(rig.walk.stopIDs == tripOrder)
    #expect(await rig.orders.requests.count == 1)

    await rig.orders.gate.open()
    #expect(await LiveDayTestSupport.eventually { await rig.orders.released == 1 })
    for _ in 0..<100 { await Task.yield() }
    #expect(rig.walk.stopIDs == tripOrder, "no reshuffle")
    #expect(rig.day?.stops.map(\.id) == tripOrder)
  }

  @Test func anUnknownProbeIsAskedInsideTheSameWait() async {
    let rig = Rig(support: .unknown)
    await rig.walk.open()
    #expect(rig.walk.stopIDs == serverOrder)
    #expect(await rig.orders.probes == 1)
    #expect(await rig.wait.asked.count == 1)
  }

  @Test func aSlowProbeOpensInTripOrderAndIsNotFollowedByACall() async {
    let rig = Rig(support: .unknown)
    await rig.orders.gate.hold()
    let opened = Task { await rig.walk.open() }
    await rig.orders.gate.arrived(1)
    await rig.wait.fire()
    await opened.value
    #expect(rig.walk.stopIDs == tripOrder)

    await rig.orders.gate.open()
    #expect(await LiveDayTestSupport.eventually { rig.capability.support == .new })
    for _ in 0..<100 { await Task.yield() }
    #expect(await rig.orders.requests.isEmpty)
    #expect(rig.walk.stopIDs == tripOrder)
  }

  @Test func anOldServerOpensInTripOrderWithNoCall() async {
    let rig = Rig(support: .old)
    await rig.walk.open()
    #expect(rig.walk.stopIDs == tripOrder)
    #expect(await rig.orders.requests.isEmpty)
    #expect(await rig.orders.probes == 0)
  }

  @Test func aFailedOrderOpensInTripOrder() async {
    let rig = Rig()
    await rig.orders.fail(TripRPCError(code: .internalError, message: "down"))
    await rig.walk.open()
    #expect(rig.walk.stopIDs == tripOrder)
    #expect(await rig.orders.requests.count == 1)
    #expect(rig.capability.support == .new)
  }

  @Test func anOrderAnsweredUnimplementedIsNotAskedForAgain() async {
    let rig = Rig()
    await rig.orders.fail(TripRPCError(code: .unimplemented, message: ""))
    await rig.walk.open()
    #expect(rig.walk.stopIDs == tripOrder)
    #expect(rig.capability.support == .old)
    await rig.walk.open()
    #expect(await rig.orders.requests.count == 1)
  }

  @Test func aCityWithOnePlacedStopIsNotAskedAbout() async {
    let rig = Rig()
    await rig.walk.open(city: "porto")
    #expect(rig.walk.stopIDs == ["d", "e"])
    #expect(rig.day?.stops.map(\.id) == ["d"])
    #expect(rig.day?.withoutLocation == 1)
    #expect(await rig.orders.requests.isEmpty)
    #expect(!rig.walk.isUnwalkable)
  }

  @Test func noFixByTheWaitOpensTheFirstCityInTripOrder() async {
    // In Porto, had the phone answered in time.
    let rig = Rig(at: portoPin)
    await rig.phone.gate.hold()
    let opened = Task { await rig.walk.open() }
    await rig.phone.gate.arrived(1)
    await rig.wait.fire()
    await opened.value
    #expect(rig.walk.cityKey == "lisbon")
    #expect(rig.walk.stopIDs == tripOrder)
    #expect(rig.walk.startFix == nil)
    #expect(await rig.orders.requests.isEmpty)

    await rig.phone.gate.open()
    #expect(await LiveDayTestSupport.eventually { await rig.phone.released == 1 })
    for _ in 0..<100 { await Task.yield() }
    #expect(rig.walk.startFix == nil, "a late fix is dropped")
    #expect(rig.walk.cityKey == "lisbon")
  }

  /// Location denied: the answer is no, and nothing waits for the 3 s.
  @Test func aPhoneThatWillNotSayWhereItIsOpensAtOnce() async {
    let rig = Rig(at: nil)
    await rig.walk.open()
    #expect(rig.walk.cityKey == "lisbon")
    #expect(rig.walk.stopIDs == tripOrder)
    #expect(rig.walk.startFix == nil)
    #expect(await rig.orders.requests.isEmpty)
  }

  @Test func aCityWithNoPlacedLeftoverIsReadyButUnwalkable() async {
    let rig = Rig(iberia(portoIsPlaced: false))
    #expect(!rig.walk.isUnwalkable)
    await rig.walk.open(city: "porto")
    #expect(rig.walk.isUnwalkable)
    #expect(rig.walk.end(walkIsOver: true)?.title == "Done for now in Porto")
    await rig.walk.open()
    #expect(!rig.walk.isUnwalkable)
  }

  @Test func nothingLeftIsItsOwnState() async {
    let rig = Rig(edited(iberia(), ["b": .done, "c": .done, "d": .done, "e": .done, "f": .done]))
    await rig.walk.open()
    #expect(rig.walk.phase == .nothingLeft)
    #expect(rig.walk.ticks == nil)
    #expect(rig.walk.stopIDs.isEmpty)
    #expect(rig.walk.end(walkIsOver: true) == nil)
    #expect(await rig.phone.reads == 0, "nowhere to walk: the phone is not asked where it is")
  }

  @Test func onlyTheNewestOpenIsShown() async {
    let rig = Rig()
    await rig.phone.gate.hold()
    let first = Task { await rig.walk.open(city: "lisbon") }
    await rig.phone.gate.arrived(1)
    await rig.walk.open(city: "porto")
    #expect(rig.walk.stopIDs == ["d", "e"])

    await rig.phone.gate.open()
    await first.value
    #expect(rig.walk.cityKey == "porto")
    #expect(rig.walk.cityName == "Porto")
    #expect(rig.walk.stopIDs == ["d", "e"])
    #expect(rig.day?.id == "trip:t1:left:porto")
    #expect(await rig.orders.requests.isEmpty)
  }

  @Test func noTicksForAMemberOrASignedOutPhone() async {
    let rig = Rig()
    await rig.walk.open()
    #expect(rig.walk.ticks != nil)
    rig.account.id = ""
    #expect(rig.walk.ticks == nil)

    var shared = iberia()
    shared.owner.id = "someone-else"
    shared.viewerRole = .viewer
    let member = Rig(shared)
    await member.walk.open()
    #expect(member.day != nil)
    #expect(member.walk.ticks == nil)
  }
}

// MARK: - Ticks

@MainActor @Suite(.serialized) struct LeftoverWalkTicksTests {
  private let down = TripRPCError(code: .unavailable, message: "down")

  @Test func aSkippedStopComesBackAndNotNowOnItSendsNothing() async throws {
    let rig = Rig()
    await rig.walk.open()
    let ticks = try #require(rig.walk.ticks)
    #expect(ticks.status("c") == .open)
    #expect(rig.walk.isComeBack("c"))
    #expect(!rig.walk.isComeBack("b"))
    await ticks.mark("c", .skipped)
    #expect(await rig.marks.sent.isEmpty)
    #expect(ticks.status("c") == .skipped)
    #expect(!rig.walk.isComeBack("c"))
    await ticks.mark("c", .open)  // StopWalk.jump: wanting it after all
    #expect(await rig.marks.sent.isEmpty)
    #expect(ticks.status("c") == .open)
    #expect(rig.walk.isComeBack("c"))
  }

  @Test func notNowLastsForOneWalk() async throws {
    let rig = Rig()
    await rig.walk.open()
    await rig.walk.ticks?.mark("c", .skipped)
    #expect(rig.walk.leftCount == 2)
    await rig.walk.open()
    #expect(rig.walk.status("c") == .open)
    #expect(rig.walk.leftCount == 3)
  }

  @Test func notNowOnAnOpenStopIsANormalSkipOnItsOwnDay() async throws {
    let rig = Rig()
    await rig.walk.open()
    let ticks = try #require(rig.walk.ticks)
    await ticks.mark("f", .skipped)
    #expect(await rig.marks.sent.last?.status == .skipped)
    #expect(await rig.marks.sent.last?.dayID == "d3")
    #expect(ticks.status("f") == .skipped)
    #expect(!rig.walk.isComeBack("f"))
    #expect(rig.store.dayID == "d1", "the Day tab stays where it was")
  }

  @Test func doneOnAComeBackStopIsSentOnItsOwnDay() async throws {
    let rig = Rig()
    await rig.walk.open()
    let ticks = try #require(rig.walk.ticks)
    await ticks.mark("c", .done)
    #expect(await rig.marks.sent.map(\.dayID) == ["d1"])
    #expect(await rig.marks.sent.last?.status == .done)
    #expect(ticks.status("c") == .done)
    #expect(!rig.walk.isComeBack("c"))
  }

  /// Done, kept offline, then "Not now": the server must hear the skip, or the Done kept
  /// before it would stand.
  @Test func aBroughtBackStopThatIsThenSkippedIsSent() async throws {
    let rig = Rig()
    await rig.walk.open()
    let ticks = try #require(rig.walk.ticks)
    await rig.marks.failAlways(down)
    await ticks.mark("c", .done)
    #expect(rig.store.isUnsent("c"))
    await rig.marks.failAlways(nil)
    await ticks.mark("c", .skipped)
    #expect(await rig.marks.sent.map(\.status) == [.skipped])
    #expect(await rig.marks.sent.last?.dayID == "d1")
    #expect(ticks.status("c") == .skipped)
  }

  /// The skip itself is still on its way, so the server's word on the stop is not known yet.
  @Test func wantingAStopWhoseSkipIsUnsentIsSent() async throws {
    let rig = Rig()
    await rig.walk.open()
    let ticks = try #require(rig.walk.ticks)
    await rig.marks.failAlways(down)
    await ticks.mark("c", .done)
    await ticks.mark("c", .skipped)
    #expect(rig.store.status(ofStop: "c") == .skipped)
    #expect(rig.store.isUnsent("c"))
    await rig.marks.failAlways(nil)
    await ticks.mark("c", .open)
    #expect(await rig.marks.sent.map(\.status) == [.open])
    #expect(ticks.status("c") == .open)
  }

  @Test func theTicksCarryEachStopsRealDayAndNoFix() async throws {
    let rig = Rig()
    await rig.walk.open()
    let ticks = try #require(rig.walk.ticks)
    #expect(ticks.tripID == "t1")
    #expect(ticks.dayID == "left:lisbon")
    #expect(ticks.accountID == "me")
    #expect(ticks.fixHost == nil)
    #expect(ticks.dayOf?("f") == "d3")
    #expect(ticks.dayOf?("c") == "d1")
    #expect(ticks.trip?().id == "t1")
  }

  /// A kept tick must not make a stop the trip lost look as if it were still there.
  @Test func aStopTheTripLostHasNoStatusEvenWithATickKept() async throws {
    let rig = Rig()
    await rig.walk.open()
    let ticks = try #require(rig.walk.ticks)
    await rig.marks.failAlways(down)
    await ticks.mark("f", .skipped)
    rig.store.adoptEdited(edited(iberia(), without: "f"))
    #expect(rig.store.status(ofStop: "f") == .skipped)
    #expect(ticks.status("f") == nil)
    #expect(ticks.dayOf?("f") == nil)
  }

  @Test func countsAndTheEndFollowShownTicks() async throws {
    let rig = Rig()
    await rig.walk.open()
    let ticks = try #require(rig.walk.ticks)
    #expect(rig.walk.cities.map(\.count) == [3, 2])
    #expect(rig.walk.leftCount == 3)
    await ticks.mark("b", .done)
    #expect(rig.walk.cities.first?.count == 2)
    #expect(rig.walk.leftCount == 2)
    #expect(rig.walk.end(walkIsOver: false) == nil)
    #expect(rig.walk.end(walkIsOver: true)?.title == "Done for now in Lisbon")
    #expect(rig.walk.end(walkIsOver: true)?.next?.key == "porto")
    await ticks.mark("c", .done)
    await ticks.mark("f", .done)
    #expect(rig.walk.leftCount == 0)
    #expect(rig.walk.end(walkIsOver: true)?.title == "All seen in Lisbon")
    #expect(rig.walk.cities.map(\.key) == ["porto"])
  }
}

// MARK: - The Walk on it

@MainActor @Suite(.serialized) struct LeftoverStopWalkTests {
  @Test func notNowOnTheComeBackStopThatIsNextSendsNothingAndMovesOn() async throws {
    let rig = Rig()
    rig.store.setOffline(true)
    try await rig.startWalking()
    #expect(rig.stopWalk.stops.map(\.id) == ["b", "c", "f"])
    #expect(rig.stopWalk.index == 0)
    try await rig.arrive(at: "b")
    #expect(rig.stopWalk.phase == .arrived)
    await rig.stopWalk.answer(done: false)
    #expect(rig.stopWalk.upcoming == 1)
    await rig.stopWalk.skip()  // the card's "Not now"
    #expect(await rig.marks.sent.isEmpty)
    #expect(rig.stopWalk.skipped.contains(1))
    #expect(rig.stopWalk.upcoming == 2)
  }

  // Review Focus 3
  @Test func theSessionAndTheLockScreenNeverCarryALeftDayToTheServer() async throws {
    let rig = Rig()
    try await rig.startWalking()
    #expect(rig.sessions.stored()?.dayID == "left:lisbon")
    let info = WalkStopPrompt.userInfo(ticks: try #require(rig.walk.ticks), stopID: "f", fix: nil)
    #expect(info[WalkStopPrompt.Key.dayID] as? String == "d3")
    #expect(WalkStopPrompt.mark(from: info)?.dayID == "d3")
    let left: [AnyHashable: Any] = [
      WalkStopPrompt.Key.tripID: "t",
      WalkStopPrompt.Key.dayID: "left:lisbon",
      WalkStopPrompt.Key.stopID: "f",
      WalkStopPrompt.Key.accountID: "u",
    ]
    #expect(WalkStopPrompt.mark(from: left) == nil)
  }

  // Review Focus 2
  @Test func theTripReadAgainKeepsTheListAndOrder() async throws {
    let rig = Rig()
    try await rig.startWalking()
    #expect(rig.current == "f")
    let without = edited(iberia(), without: "f")
    await rig.stopWalk.rebuild(from: without)
    #expect(rig.stopWalk.stops.map(\.id) == ["f", "b", "c"], "frozen")
    #expect(rig.stopWalk.index == 1, "moved on from the stop that left")
    #expect(rig.stopWalk.phase == .walking)
    #expect(rig.stopWalk.navigator.destination?.name == "B")

    await rig.stopWalk.rebuild(from: edited(without, ["b": .done]))
    #expect(rig.stopWalk.stops.map(\.id) == ["f", "b", "c"])
    #expect(rig.stopWalk.visited.contains(1))
    #expect(rig.stopWalk.phase == .walking)
    #expect(rig.current == "c", "the stop that came back is still offered")
  }

  @Test func anEditElsewhereInTheTripLeavesTheWalkWhereItWas() async throws {
    let rig = Rig()
    try await rig.startWalking()
    await rig.stopWalk.rebuild(from: edited(iberia(), without: "d", ["b": .done]))
    #expect(rig.current == "f")
    #expect(rig.stopWalk.phase == .walking)
    #expect(rig.stopWalk.day?.id == "trip:t1:left:lisbon")
  }

  @Test func theLastStopGoneFinishesTheWalk() async throws {
    let rig = Rig()
    try await rig.startWalking()
    await rig.stopWalk.rebuild(from: edited(iberia(), without: "f", ["b": .done, "c": .done]))
    #expect(rig.stopWalk.phase == .done)
    #expect(rig.sessions.stored() == nil)
  }

  @Test func arrivedTheNextStopIsLookedAtAgain() async throws {
    let rig = Rig()
    try await rig.startWalking()
    try await rig.arrive(at: "f")
    await rig.stopWalk.answer(done: true)
    #expect(rig.stopWalk.navigator.destination?.name == "B")
    await rig.stopWalk.rebuild(from: edited(iberia(), without: "b", ["f": .done]))
    #expect(rig.stopWalk.phase == .arrived)
    #expect(rig.stopWalk.index == 0)
    #expect(rig.stopWalk.upcoming == 2)
    #expect(rig.stopWalk.navigator.destination?.name == "C")
  }

  /// Seen on another device while it is walked to. That moves no version, so no rebuild runs:
  /// the walk keeps heading there, and once there it goes on.
  @Test func theStopBeingWalkedToSeenElsewhereDoesNotHoldTheWalk() async throws {
    let rig = Rig()
    try await rig.startWalking()
    await rig.server.change { $0.days[2].stops[0].status = .done }
    await rig.store.reload()
    await rig.stopWalk.rebuild(from: rig.store.trip)
    #expect(rig.stopWalk.visited == [0])
    #expect(rig.current == "f")
    #expect(rig.stopWalk.phase == .walking)

    try await rig.arrive(at: "f")
    #expect(rig.stopWalk.phase == .arrived)
    #expect(rig.stopWalk.upcoming == 1)
    await rig.stopWalk.walkToNext()
    #expect(rig.current == "b")
    #expect(rig.stopWalk.phase == .walking)
    #expect(await rig.marks.sent.isEmpty)
  }

  /// The same for the stop that is next: it is passed over.
  @Test func theNextStopSeenElsewhereIsPassedOver() async throws {
    let rig = Rig()
    try await rig.startWalking()
    try await rig.arrive(at: "f")
    await rig.stopWalk.answer(done: true)
    #expect(rig.stopWalk.upcoming == 1)
    await rig.server.change {
      $0.days[2].stops[0].status = .done
      $0.days[0].stops[1].status = .done
    }
    await rig.store.reload()
    #expect(rig.stopWalk.upcoming == 2)
    await rig.stopWalk.walkToNext()
    #expect(rig.current == "c")
    #expect(rig.stopWalk.navigator.destination?.name == "C")
  }
}

// MARK: - Nothing left to walk to

extension LeftoverStopWalkTests {
  @Test func theLastStopSeenElsewhereEndsTheLeftoversWalk() async throws {
    let rig = Rig()
    try await rig.startWalking()
    try await rig.arrive(at: "f")
    await rig.stopWalk.answer(done: true)
    await rig.server.change {
      $0.days[2].stops[0].status = .done
      $0.days[0].stops[1].status = .done
      $0.days[0].stops[2].status = .done
    }
    await rig.store.reload()
    #expect(rig.stopWalk.phase == .arrived)
    try await rig.arrive(at: "f")
    #expect(rig.stopWalk.phase == .done)
    #expect(rig.sessions.stored() == nil)
    #expect(rig.walk.end(walkIsOver: true)?.title == "All seen in Lisbon")
  }
}
// MARK: - A stop the trip lost

extension LeftoverStopWalkTests {
  @Test func aQuestionAboutALostStopIsWithdrawnAndTheNextIsShown() async throws {
    let rig = Rig()
    try await rig.startWalking()
    try await rig.arrive(at: "f")
    #expect(rig.stopWalk.isOffered(0))
    await rig.stopWalk.rebuild(from: edited(iberia(), without: "f"))
    #expect(rig.stopWalk.offer == nil)
    #expect(rig.stopWalk.phase == .arrived)
    #expect(rig.stopWalk.upcoming == 1)
    #expect(rig.stopWalk.navigator.destination?.name == "B")
    await rig.stopWalk.answer(done: true)
    #expect(await rig.marks.sent.isEmpty)
  }

  @Test func aQuestionAboutALostLastStopEndsTheWalk() async throws {
    let rig = Rig(edited(iberia(), ["b": .done, "c": .done]))
    try await rig.startWalking()
    try await rig.arrive(at: "f")
    #expect(rig.stopWalk.isOffered(0))
    await rig.stopWalk.rebuild(from: edited(rig.store.trip, without: "f"))
    #expect(rig.stopWalk.offer == nil)
    #expect(rig.stopWalk.phase == .done)
    #expect(rig.sessions.stored() == nil)
  }

  /// Skipped elsewhere is not gone: the traveller is there and can still say Done.
  @Test func aQuestionAboutAStopSkippedElsewhereStays() async throws {
    let rig = Rig()
    try await rig.startWalking()
    try await rig.arrive(at: "f")
    await rig.stopWalk.rebuild(from: edited(iberia(), ["f": .skipped]))
    #expect(rig.stopWalk.isOffered(0))
    await rig.stopWalk.answer(done: true)
    #expect(await rig.marks.sent.map(\.status) == [.done])
  }

  /// Taken out on the Day tab, which hands the walk no trip.
  @Test func theStopBeingWalkedToTakenOutOnTheDayTabIsLeft() async throws {
    let rig = Rig()
    try await rig.startWalking()
    rig.store.select(dayID: "d3")
    rig.store.remove(stopID: "f")
    #expect(rig.current == "f")
    try await rig.arrive(at: "f")
    #expect(rig.current == "b")
    #expect(rig.stopWalk.phase == .walking)
    #expect(rig.stopWalk.offer == nil)
    #expect(rig.stopWalk.navigator.destination?.name == "B")
    #expect(rig.stopWalk.stops.map(\.id) == ["f", "b", "c"])
  }

  @Test func theLastStopTakenOutOnTheDayTabEndsTheWalk() async throws {
    let rig = Rig(edited(iberia(), ["b": .done, "c": .done]))
    try await rig.startWalking()
    rig.store.select(dayID: "d3")
    rig.store.remove(stopID: "f")
    await rig.stopWalk.followTicks()
    #expect(rig.stopWalk.phase == .done)
  }

  @Test func aQuestionAboutAStopTakenOutOnTheDayTabIsWithdrawn() async throws {
    let rig = Rig()
    try await rig.startWalking()
    try await rig.arrive(at: "f")
    rig.store.select(dayID: "d3")
    rig.store.remove(stopID: "f")
    await rig.stopWalk.followTicks()
    #expect(rig.stopWalk.offer == nil)
    #expect(rig.stopWalk.phase == .arrived)
    #expect(rig.stopWalk.upcoming == 1)
  }
}

// MARK: - The visit a Done files

@MainActor @Suite(.serialized) struct WalkDoneVisitTests {
  /// Day 1 with b and c both open: a day walk's trip.
  private var dayTrip: Loci_Trip_TripDraft { edited(iberia(), ["c": .open]) }

  @Test func aDoneFilesItsVisitOnce() async throws {
    let rig = Rig()
    try await rig.startWalking()
    try await rig.arrive(at: "f")
    await rig.stopWalk.answer(done: true)
    #expect(rig.visits.names == ["F"])
  }

  @Test func aDoneOnALostLeftoverFilesNothingAndMovesOn() async throws {
    let rig = Rig()
    try await rig.startWalking()
    try await rig.arrive(at: "f")
    try rig.remove("f")
    await rig.stopWalk.answer(done: true)
    #expect(rig.visits.names.isEmpty)
    #expect(await rig.marks.sent.isEmpty)
    #expect(rig.stopWalk.offer == nil)
    #expect(rig.stopWalk.phase == .arrived)
    #expect(rig.stopWalk.upcoming == 1)
  }

  @Test func aDoneOnTheLastLostLeftoverEndsTheWalk() async throws {
    let rig = Rig(edited(iberia(), ["b": .done, "c": .done]))
    try await rig.startWalking()
    try await rig.arrive(at: "f")
    try rig.remove("f")
    await rig.stopWalk.answer(done: true)
    #expect(rig.visits.names.isEmpty)
    #expect(rig.stopWalk.phase == .done)
  }

  @Test func aDoneOnALostStopOfADayWalkFilesNothing() async throws {
    let rig = Rig(dayTrip)
    try await rig.startDayWalk()
    try await rig.arrive(at: "b")
    try rig.remove("b")
    await rig.stopWalk.answer(done: true)
    #expect(rig.visits.names.isEmpty)
    #expect(rig.stopWalk.upcoming == 2)

    await rig.stopWalk.walkToNext()
    try await rig.arrive(at: "c")
    try rig.remove("c")
    await rig.stopWalk.answer(done: true)
    #expect(rig.visits.names.isEmpty)
    #expect(await rig.marks.sent.isEmpty)
    #expect(rig.stopWalk.phase == .done)
  }

  /// The store still answers for a lost stop it has ticked before; the trip does not have it.
  @Test func aLostStopTickedBeforeIsStillLost() async throws {
    let rig = Rig(edited(iberia(), ["b": .done, "c": .open]))
    try await rig.startDayWalk()
    await rig.store.markAnywhere(stopID: "c", .skipped)
    await rig.stopWalk.jump(to: 2)  // opens it again
    try await rig.arrive(at: "c")
    try rig.remove("c")
    #expect(rig.store.status(ofStop: "c") == .open)
    await rig.stopWalk.answer(done: true)
    #expect(rig.visits.names.isEmpty)
    #expect(rig.stopWalk.offer == nil)
    #expect(rig.stopWalk.phase == .done)
  }

  /// Lost while its tick is on its way.
  @Test(arguments: [true, false]) func aStopLostDuringItsDoneFilesNothing(isDayWalk: Bool) async throws {
    let rig = Rig(dayTrip)
    if isDayWalk { try await rig.startDayWalk() } else { try await rig.startWalking() }
    let id = isDayWalk ? "b" : "f"
    try await rig.arrive(at: id)
    await rig.marks.gate.hold()
    let answered = Task { await rig.stopWalk.answer(done: true) }
    await rig.marks.gate.arrived(1)
    try rig.remove(id)
    await rig.marks.gate.open()
    await answered.value
    #expect(rig.visits.names.isEmpty)
    #expect(rig.stopWalk.phase == .arrived)
  }

  /// Kept offline, a Done is still a Done.
  @Test func theLastDoneKeptOfflineFilesItsVisitAndEndsTheWalk() async throws {
    let rig = Rig(edited(iberia(), ["b": .done]))
    rig.store.setOffline(true)
    await rig.marks.failAlways(TripRPCError(code: .unavailable, message: "down"))
    await rig.store.markAnywhere(stopID: "c", .open)
    try await rig.startDayWalk()
    try await rig.arrive(at: "c")
    await rig.stopWalk.answer(done: true)
    #expect(rig.store.isUnsent("c"))
    #expect(rig.visits.names == ["C"])
    #expect(rig.stopWalk.phase == .done)
  }
}
