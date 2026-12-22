import CoreLocation
import Foundation
import LociConnectProto
import SwiftProtobuf
import Testing

@testable import loci

/// A leftovers walk, the store behind it and a Walk that uses no phone.
@MainActor struct LeftoverRig {
  static let lisbon = LiveDayFixtures.baixa

  let walk: LeftoverWalk
  let store: LiveDayStore
  let stopWalk: StopWalk

  /// `stopWalk` hands in a walk already under way. `onFix` runs as the phone's position is asked for.
  init(_ trip: Loci_Trip_TripDraft, stopWalk: StopWalk? = nil, onFix: @escaping @MainActor @Sendable () -> Void = {}) {
    let suite = UserDefaults(suiteName: "leftover-rig-\(UUID().uuidString)") ?? .standard
    let capability = StopOrderCapability()
    // Trip order, with no call.
    capability.set(.old)
    store = LiveDayStore(
      trip: trip,
      dayID: trip.days.first?.id ?? "",
      client: FakeTripServer(trip).client,
      marks: FakeMarks().client,
      cache: RouteLegCache(directions: FakeDirections().closure, pacing: .init(limit: 10_000)),
      preferences: OriginStore(defaults: suite),
      outbox: StopMarkOutbox(defaults: suite),
      ledger: StopVisitLedger(defaults: suite),
      capability: capability,
      accountID: { "me" },
      delay: { _ in },
      pause: { _ in }
    )
    walk = LeftoverWalk(
      store: store,
      fix: {
        await onFix()
        return LiveDayFixtures.baixa
      },
      accountID: { "me" }
    )
    let navigator = WalkNavigator(directions: { from, to in
      WalkNavigator.Leg(coordinates: [from, to], meters: WalkingRoute.distance(from, to), expectedTravelTime: 120)
    })
    self.stopWalk = stopWalk ?? StopWalk(navigator: navigator, live: false, sessions: WalkSessionStore(defaults: suite))
  }

  var day: WalkDay? {
    guard case .ready(let day) = walk.phase else { return nil }
    return day
  }

  /// The stop the Walk is at or heading for.
  var current: String? { stopWalk.stops.indices.contains(stopWalk.index) ? stopWalk.stops[stopWalk.index].id : nil }

  /// Opens the leftovers and starts the Walk on them.
  func startWalking(city: String? = nil) async throws {
    await walk.open(city: city)
    await stopWalk.start(try #require(day), from: Self.lisbon, ticks: try #require(walk.ticks))
  }

  /// A plain walk on the trip's first day.
  func startDayWalk() async throws {
    let day = try #require(store.trip.days.first)
    await stopWalk.start(
      WalkDay.from(trip: store.trip, day: day),
      from: Self.lisbon,
      ticks: WalkTicks(store: store, dayID: day.id, accountID: "me")
    )
  }

  /// Two accurate fixes on the stop's pin.
  func arrive(at id: String) async throws {
    let pin = try #require(stopWalk.stops.first { $0.id == id }).coordinate
    for _ in 0..<2 {
      await stopWalk.ingest(CLLocation(coordinate: pin, altitude: 0, horizontalAccuracy: 5, verticalAccuracy: 5, timestamp: Date()))
    }
  }

  /// Lisbon on day 1 (a done, b open, c skipped, f open), Porto on day 2 (d, e).
  static func iberia(
    lisbon: [Loci_Trip_TripStopStatus] = [.done, .open, .skipped, .open],
    porto: [Loci_Trip_TripStopStatus] = [.open, .open],
    portoIsPlaced: Bool = true,
    id: String = "t1"
  ) -> Loci_Trip_TripDraft {
    let first = zip(["a", "b", "c", "f"], lisbon).enumerated().map { i, stop in
      LiveDayFixtures.stop(stop.0, north: Double(i + 1), status: stop.1)
    }
    let second = zip(["d", "e"], porto).enumerated().map { i, stop in
      LiveDayFixtures.stop(stop.0, north: portoIsPlaced ? 245 + Double(i) : nil, status: stop.1)
    }
    var trip = LiveDayFixtures.trip(
      [LiveDayFixtures.day("d1", first, city: "Lisbon"), LiveDayFixtures.day("d2", second, city: "Porto", number: 2)], city: ""
    )
    trip.id = id
    trip.title = "Iberia"
    trip.savedAt = .init(date: .now)
    return trip
  }
}

/// What the walk's card says of what is left.
@MainActor struct LeftoverCardTests {
  private let utc = TimeZone(identifier: "UTC") ?? .gmt
  /// 20 April 2026, noon UTC.
  private let now = Date(timeIntervalSince1970: 1_776_686_400)

  private func card(_ rig: LeftoverRig, over: Bool, offersMore: Bool = true) -> LeftoverCard {
    LeftoverCard(walk: rig.walk, walkIsOver: over, trip: rig.store.trip, now: now, timeZone: utc, offersMore: offersMore)
  }

  @Test func theCardWhileWalkingAndAtTheEnd() async throws {
    let rig = LeftoverRig(LeftoverRig.iberia())
    try await rig.startWalking()
    #expect(card(rig, over: false) == LeftoverCard(count: "3 left", endTitle: nil, next: nil, stamp: nil))
    #expect(card(rig, over: true).endTitle == "Done for now in Lisbon")

    let ticks = try #require(rig.walk.ticks)
    for id in ["b", "c", "f"] { await ticks.mark(id, .done) }
    let end = card(rig, over: true)
    #expect(end.endTitle == "All seen in Lisbon")
    #expect(end.next == LeftoverCity(key: "porto", name: "Porto", count: 2))
    #expect(end.stamp == nil)
  }

  @Test func theLastCityOfAFinishedTripShowsTheStamp() async throws {
    var trip = LeftoverRig.iberia(lisbon: [.done, .done, .done, .open], porto: [.done, .done])
    let twelfth = Google_Protobuf_Timestamp(date: Date(timeIntervalSince1970: 1_775_995_200))
    trip.finishedAt = twelfth
    trip.walkVisits = 3
    trip.days[0].stops[3].statusAt = twelfth
    let rig = LeftoverRig(trip)
    try await rig.startWalking()
    #expect(card(rig, over: true).stamp == nil, "a stop is still open")
    await (try #require(rig.walk.ticks)).mark("f", .done)
    #expect(card(rig, over: false).stamp == nil)
    let end = card(rig, over: true)
    #expect(end.endTitle == "All seen in Lisbon")
    #expect(end.next == nil)
    #expect(end.stamp?.hasPrefix("Every stop · ") == true)
    #expect(end.stamp?.hasSuffix(" · over 3 visits") == true)
  }
  @Test func withTheSwitchOffTheEndOffersNoCityAndNoStamp() async throws {
    let rig = LeftoverRig(LeftoverRig.iberia())
    try await rig.startWalking()
    #expect(card(rig, over: false, offersMore: false).count == "3 left")
    #expect(card(rig, over: true).next != nil)
    #expect(card(rig, over: true, offersMore: false) == LeftoverCard(count: "3 left", endTitle: "Done for now in Lisbon", next: nil, stamp: nil))

    var trip = LeftoverRig.iberia(lisbon: [.done, .done, .done, .open], porto: [.done, .done])
    trip.finishedAt = Google_Protobuf_Timestamp(date: now)
    let last = LeftoverRig(trip)
    try await last.startWalking()
    await (try #require(last.walk.ticks)).mark("f", .done)
    #expect(card(last, over: true).stamp != nil)
    #expect(card(last, over: true, offersMore: false) == LeftoverCard(count: "0 left", endTitle: "All seen in Lisbon", next: nil, stamp: nil))
  }
}
