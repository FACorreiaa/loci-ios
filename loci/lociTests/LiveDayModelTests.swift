import CoreLocation
import Foundation
import LociConnectProto
import Testing

@testable import loci

struct LiveDayModelTests {
  private typealias Fixtures = LiveDayFixtures

  @Test func readsStatusPositionAndCity() throws {
    var pasted = Fixtures.stop("pasted", north: 2)
    var stored = Fixtures.stop("stored", north: nil, status: .done)
    stored.poi.latitude = 38.72
    stored.poi.longitude = -9.13
    stored.poi.name = "Stored place"
    pasted.name = ""
    let trip = Fixtures.trip([Fixtures.day("d1", [stored, pasted, Fixtures.stop("nowhere", north: nil, status: .skipped)])])

    let model = try #require(LiveDayModel(trip: trip, dayID: "d1"))
    #expect(model.cityName == "Lisbon")
    #expect(model.stops.map(\.status) == [.done, .open, .skipped])
    #expect(model.stops[0].coordinate?.latitude == 38.72)
    #expect(model.stops[0].place?.city == "Lisbon")
    #expect(abs((model.stops[1].coordinate?.latitude ?? 0) - 38.73) < 1e-9)
    #expect(model.stops[2].place == nil)
    #expect(model.stops.allSatisfy { !$0.isLocked })
    #expect(LiveDayModel(trip: trip, dayID: "missing") == nil)
  }

  @Test func aLockedStopIsLocked() throws {
    var kept = Fixtures.stop("kept")
    kept.locked = true
    let model = try #require(LiveDayModel(trip: Fixtures.trip([Fixtures.day("d1", [kept, Fixtures.stop("free", north: 1)])]), dayID: "d1"))
    #expect(model.stops.map(\.isLocked) == [true, false])
  }

  @Test func zeroZeroIsNoPosition() throws {
    var stop = Fixtures.stop("a", north: nil)
    stop.latitude = 0
    stop.longitude = 0
    let model = try #require(LiveDayModel(trip: Fixtures.trip([Fixtures.day("d1", [stop])]), dayID: "d1"))
    #expect(model.stops[0].place == nil)
    #expect(model.routeStops.isEmpty)
  }

  @Test func routeLeavesOutDoneSkippedAndPositionless() throws {
    let stops = [
      Fixtures.stop("a", status: .done),
      Fixtures.stop("b", north: 1),
      Fixtures.stop("c", north: nil),
      Fixtures.stop("d", north: 2, status: .skipped),
      Fixtures.stop("e", north: 3, status: .open),
    ]
    let model = try #require(LiveDayModel(trip: Fixtures.trip([Fixtures.day("d1", stops)]), dayID: "d1"))
    #expect(model.stops.map(\.id) == ["a", "b", "c", "d", "e"])
    #expect(model.routeStops.map(\.id) == ["b", "e"])
    #expect(!model.isAllDone)
  }

  @Test func ticksMadeHereWinOverTheTrip() throws {
    let trip = Fixtures.trip([Fixtures.day("d1", [Fixtures.stop("a"), Fixtures.stop("b", status: .done)])])
    let model = try #require(LiveDayModel(trip: trip, dayID: "d1", statuses: ["a": .skipped, "b": .open]))
    #expect(model.stops.map(\.status) == [.skipped, .open])
  }

  @Test func allDoneNeedsStopsAndNoneOpen() throws {
    let done = Fixtures.trip([Fixtures.day("d1", [Fixtures.stop("a", status: .done), Fixtures.stop("b", status: .skipped)])])
    #expect(try #require(LiveDayModel(trip: done, dayID: "d1")).isAllDone)
    #expect(try #require(LiveDayModel(trip: done, dayID: "d1")).routeStops.isEmpty)
    let empty = Fixtures.trip([Fixtures.day("d1", [])])
    #expect(try !#require(LiveDayModel(trip: empty, dayID: "d1")).isAllDone)
  }

  @Test func dayCityAndItsHotel() throws {
    var trip = Fixtures.trip([Fixtures.day("d1", [Fixtures.stop("a")]), Fixtures.day("d2", [Fixtures.stop("b")], city: "Pôrto", number: 2)])
    trip.stays = [Fixtures.stay(city: "Lisbon", north: nil), Fixtures.stay(city: "porto", north: 5)]
    #expect(try #require(LiveDayModel(trip: trip, dayID: "d1")).hotel == nil)
    let porto = try #require(LiveDayModel(trip: trip, dayID: "d2"))
    #expect(porto.cityName == "Pôrto")
    #expect(porto.hotel?.name == "Hotel porto")
    #expect(porto.stops[0].cityName == "Pôrto")
  }

  @Test func statusNeverGoesOutUnspecified() {
    #expect(LiveStopStatus(.unspecified) == .open)
    #expect(LiveStopStatus(.UNRECOGNIZED(9)) == .open)
    #expect([LiveStopStatus.open, .done, .skipped].map(\.proto) == [.open, .done, .skipped])
  }
}

struct DoubtfulPositionTests {
  private typealias Fixtures = LiveDayFixtures

  @Test func notFoundIsFlaggedOnlyNextToACheckedStop() {
    let covered = Fixtures.trip([
      Fixtures.day("d1", [Fixtures.stop("a", check: .notFound), Fixtures.stop("b", check: .checked), Fixtures.stop("c")])
    ])
    #expect(DoubtfulPosition.stopIDs(in: covered) == ["a"])

    // A city the server has no map for: every stop is NOT_FOUND, none is flagged.
    let uncovered = Fixtures.trip([Fixtures.day("d1", [Fixtures.stop("a", check: .notFound), Fixtures.stop("b", check: .notFound)])])
    #expect(DoubtfulPosition.stopIDs(in: uncovered).isEmpty)
  }

  @Test func theCheckedStopMayBeOnAnotherDayOfTheSameCity() {
    let trip = Fixtures.trip([
      Fixtures.day("d1", [Fixtures.stop("a", check: .notFound)]),
      Fixtures.day("d2", [Fixtures.stop("b", check: .checked)], city: "lisbon", number: 2),
      Fixtures.day("d3", [Fixtures.stop("c", check: .notFound)], city: "Tokyo", number: 3),
    ])
    #expect(DoubtfulPosition.stopIDs(in: trip) == ["a"])
  }

  @Test func aPinFarFromItsStoredPlaceIsNotFlagged() {
    // The traveller's own pin, 2.2 km from the stored place: theirs to choose.
    var moved = Fixtures.stop("moved", north: 0, check: .checked)
    moved.poi.latitude = Fixtures.baixa.latitude + 0.02
    moved.poi.longitude = Fixtures.baixa.longitude
    #expect(!DoubtfulPosition.isSuspect(moved))

    let trip = Fixtures.trip([Fixtures.day("d1", [moved, Fixtures.stop("b", check: .checked)])])
    #expect(DoubtfulPosition.stopIDs(in: trip).isEmpty)
  }

  @Test func modelCarriesTheFlag() throws {
    let trip = Fixtures.trip([Fixtures.day("d1", [Fixtures.stop("a", check: .notFound), Fixtures.stop("b", check: .checked)])])
    #expect(try #require(LiveDayModel(trip: trip, dayID: "d1")).stops.map(\.isDoubtful) == [true, false])
  }
}

struct TripOrderTests {
  private typealias Fixtures = LiveDayFixtures

  @Test func appliesAnOrderAndRenumbers() {
    let trip = TripOrder.applying(order: ["c", "a", "gone", "c"], dayID: "d1", to: Fixtures.trip(stops: ["a", "b", "c"]))
    #expect(Fixtures.order(trip) == ["c", "a", "b"])
    #expect(trip.days[0].stops.map(\.orderIndex) == [0, 1, 2])
  }

  @Test func dropCountsTheIndexWithTheStopLiftedOut() {
    #expect(TripOrder.dropping("a", at: 2, in: ["a", "b", "c"]) == ["b", "c", "a"])
    #expect(TripOrder.dropping("c", at: 0, in: ["a", "b", "c"]) == ["c", "a", "b"])
    #expect(TripOrder.dropping("b", at: 9, in: ["a", "b", "c"]) == ["a", "c", "b"])
    #expect(TripOrder.dropping("x", at: 0, in: ["a", "b"]) == ["a", "b"])
  }

  @Test func movesAStopToAnotherDay() {
    let trip = Fixtures.trip([
      Fixtures.day("d1", [Fixtures.stop("a"), Fixtures.stop("b")]),
      Fixtures.day("d2", [Fixtures.stop("c")], number: 2),
    ])
    let moved = TripOrder.applyingMove(stopID: "a", toDayID: "d2", toIndex: 1, to: trip)
    #expect(Fixtures.order(moved) == ["b"])
    #expect(Fixtures.order(moved, day: "d2") == ["c", "a"])
    #expect(TripOrder.applyingMove(stopID: "nope", toDayID: "d2", toIndex: 0, to: trip) == trip)
  }
}

struct DropAmongOpenTests {
  /// The day after dragging `stop` to `openIndex` of the open stops.
  private func day(_ ids: [String], open: [String], drag stop: String, to openIndex: Int) -> [String]? {
    TripOrder.indexAmongAll(dropping: stop, atOpenIndex: openIndex, open: open, in: ids).map { TripOrder.dropping(stop, at: $0, in: ids) }
  }

  @Test func doneStopsAtTheStartStayThere() {
    // x and y are done; the rows shown are a, b, c.
    let ids = ["x", "y", "a", "b", "c"]
    #expect(day(ids, open: ["a", "b", "c"], drag: "c", to: 0) == ["x", "y", "c", "a", "b"])
    #expect(day(ids, open: ["a", "b", "c"], drag: "a", to: 2) == ["x", "y", "b", "c", "a"])
  }

  @Test func aDoneStopInTheMiddleKeepsItsNeighbours() {
    let ids = ["a", "x", "b", "c"]
    // c goes right after a, the open stop it now follows; x still follows them.
    #expect(day(ids, open: ["a", "b", "c"], drag: "c", to: 1) == ["a", "c", "x", "b"])
    // a goes right after b.
    #expect(day(ids, open: ["a", "b", "c"], drag: "a", to: 1) == ["x", "b", "a", "c"])
    // b leads: right before a, the open stop that now follows it.
    #expect(day(ids, open: ["a", "b", "c"], drag: "b", to: 0) == ["b", "a", "x", "c"])
  }

  @Test func doneStopsAtTheEndStayLast() {
    let ids = ["a", "b", "c", "x", "y"]
    #expect(day(ids, open: ["a", "b", "c"], drag: "a", to: 2) == ["b", "c", "a", "x", "y"])
    #expect(day(ids, open: ["a", "b", "c"], drag: "c", to: 0) == ["c", "a", "b", "x", "y"])
  }

  @Test func aDropThatMovesNothingIsNil() {
    #expect(day(["a", "x", "b"], open: ["a", "b"], drag: "a", to: 0) == nil)
    #expect(day(["x", "a"], open: ["a"], drag: "a", to: 0) == nil)
    #expect(day(["a", "b"], open: ["a", "b"], drag: "gone", to: 1) == nil)
  }
}

struct RouteEstimateTests {
  private let from = LiveDayFixtures.baixa
  // 0.01 degrees of latitude: 1,111.95 m on a 6,371 km sphere.
  private let to = CLLocationCoordinate2D(latitude: LiveDayFixtures.baixa.latitude + 0.01, longitude: LiveDayFixtures.baixa.longitude)

  @Test func straightLineTimesOnePointThreeAtTheModeSpeed() throws {
    let walk = RouteEstimate.leg(from: from, to: to, mode: .walk)
    #expect(abs(walk.meters - 1445.5) < 1)
    #expect(abs(try #require(walk.seconds) - walk.meters / 1.3) < 0.001)
    #expect(walk.isEstimate)
    #expect(walk.coordinates.count == 2)
    #expect(abs(try #require(RouteEstimate.leg(from: from, to: to, mode: .bike).seconds) - walk.meters / 4.2) < 0.001)
    #expect(abs(try #require(RouteEstimate.leg(from: from, to: to, mode: .car).seconds) - walk.meters / 7) < 0.001)
    #expect(RouteEstimate.leg(from: from, to: to, mode: .transit).seconds == nil)
  }

  @Test func totalsSumAndSayWhenTheyAreEstimates() {
    let real = RouteLeg(coordinates: [], meters: 100, seconds: 60)
    let estimate = RouteEstimate.leg(from: from, to: to, mode: .walk)
    #expect(RouteTotals([real, real]) == RouteTotals([RouteLeg(coordinates: [], meters: 200, seconds: 120)]))
    #expect(!RouteTotals([real]).isEstimate)
    #expect(RouteTotals([real, estimate]).isEstimate)
    #expect(RouteTotals([real, RouteLeg(coordinates: [], meters: 5, seconds: nil)]).seconds == nil)
    #expect(RouteTotals([]).seconds == 0)
  }
}
