import CoreLocation
import Foundation
import LociConnectProto
import Testing

@testable import loci

private func place(_ lat: Double, _ lon: Double) -> CLLocationCoordinate2D {
  CLLocationCoordinate2D(latitude: lat, longitude: lon)
}

private let lisbonFix = place(38.7223, -9.1393)
private let portoFix = place(41.1579, -8.6291)
private let madridFix = place(40.4168, -3.7038)

private func stop(
  _ id: String,
  _ index: Int,
  _ status: Loci_Trip_TripStopStatus = .open,
  at coordinate: CLLocationCoordinate2D? = place(38.72, -9.14)
) -> Loci_Trip_TripStop {
  var stop = Loci_Trip_TripStop()
  stop.id = id
  stop.name = "Stop \(id)"
  stop.orderIndex = Int32(index)
  stop.status = status
  if let coordinate {
    stop.latitude = coordinate.latitude
    stop.longitude = coordinate.longitude
  }
  return stop
}

private func day(_ id: String, _ number: Int, city: String, _ stops: [Loci_Trip_TripStop]) -> Loci_Trip_TripDay {
  var day = Loci_Trip_TripDay()
  day.id = id
  day.dayNumber = Int32(number)
  day.cityName = city
  day.stops = stops
  return day
}

private func draft(id: String = "t1", title: String = "Iberia", city: String = "", days: [Loci_Trip_TripDay]) -> Loci_Trip_TripDraft {
  var trip = Loci_Trip_TripDraft()
  trip.id = id
  trip.title = title
  trip.cityName = city
  trip.days = days
  return trip
}

private let trip = draft(days: [
  day("d3", 3, city: "Lisbon", [stop("f", 0)]),
  day("d1", 1, city: "Lisbon", [stop("c", 2, .skipped), stop("a", 0, .done), stop("b", 1)]),
  day("d2", 2, city: "Porto", [stop("d", 0, at: portoFix), stop("e", 1, at: nil)]),
])

private let noCityTrip = draft(title: "Roads", days: [day("x1", 1, city: "", [stop("x", 0)])])

private func leftStop(_ id: String, city: String = "lisbon", at coordinate: CLLocationCoordinate2D?) -> LeftoverStop {
  LeftoverStop(
    id: id,
    dayID: "d",
    cityKey: city,
    cityName: city,
    isSkipped: false,
    latitude: coordinate?.latitude,
    longitude: coordinate?.longitude
  )
}

struct LeftoversTests {
  private let left = Leftovers.stops(in: trip)

  @Test func openAndSkippedStopsInTripOrderWithTheirOwnDay() {
    #expect(left.map(\.id) == ["b", "c", "d", "e", "f"])
    #expect(left.map(\.dayID) == ["d1", "d1", "d2", "d2", "d3"])
    #expect(left[1].isSkipped)
    #expect(Leftovers.cities(left) == [.init(key: "lisbon", name: "Lisbon", count: 3), .init(key: "porto", name: "Porto", count: 2)])
  }

  @Test func aShownTickMovesAStopOutOrIn() {
    #expect(Leftovers.stops(in: trip, statusOf: { $0 == "b" ? .done : nil }).map(\.id) == ["c", "d", "e", "f"])
    #expect(Leftovers.stops(in: trip, statusOf: { $0 == "a" ? .open : nil }).map(\.id) == ["a", "b", "c", "d", "e", "f"])
  }

  @Test func theCityIsTheOneAskedThenTheNearestWithin30KmThenTheFirst() {
    #expect(Leftovers.chooseCity(left, asked: "porto", fix: lisbonFix) == "porto")
    #expect(Leftovers.chooseCity(left, asked: "faro", fix: portoFix) == "porto")
    #expect(Leftovers.chooseCity(left, asked: nil, fix: madridFix) == "lisbon")
    #expect(Leftovers.chooseCity(left, asked: nil, fix: nil) == "lisbon")
    #expect(Leftovers.chooseCity([], asked: nil, fix: nil) == nil)
  }

  @Test func theKeyFoldsMarksCaseAndPunctuation() {
    #expect(Leftovers.key("São  Paulo!") == "sao paulo")
    #expect(Leftovers.key("").isEmpty)
  }

  @Test func theOrderRequestHoldsOnlyPlacedStopsAndAtMost25() {
    let plan = Leftovers.orderPlan(left, cityKey: "porto", origin: portoFix)
    #expect(plan.request == nil)
    #expect(plan.tripOrder == ["d", "e"])
    let thirty = (0..<30).map { leftStop("s\($0)", at: place(38.7 + Double($0) * 0.01, -9.14)) }
    let big = Leftovers.orderPlan(thirty, cityKey: "lisbon", origin: lisbonFix)
    #expect(big.request?.points.count == 25)
    #expect(big.request?.points.allSatisfy { !$0.fixed && $0.hasPosition } == true)
    #expect(big.request?.hasOrigin == true)
    #expect(big.tripOrder.count == 30)
    let noOrigin = Leftovers.orderPlan(thirty, cityKey: "lisbon", origin: nil)
    #expect(noOrigin.request?.points.map(\.id) == thirty.prefix(25).map(\.id))
    #expect(noOrigin.request?.hasOrigin == false)
    #expect(big.request?.points.map(\.id).contains("s0") == true)
    #expect(big.request?.points.map(\.id).contains("s29") == false)
  }

  @Test func anAnswerLeadsAndTheRestFollowInTripOrder() {
    let plan = Leftovers.orderPlan(left, cityKey: "lisbon", origin: nil)
    #expect(Leftovers.order(plan, answer: ["f", "b", "c"]) == ["f", "b", "c"])
    #expect(Leftovers.order(plan, answer: ["f", "b"]) == ["b", "c", "f"])
    #expect(Leftovers.order(plan, answer: ["f", "f", "b"]) == ["b", "c", "f"])
    #expect(Leftovers.order(plan, answer: nil) == ["b", "c", "f"])
  }

  @Test func anUnplacedStopFollowsTheAnswerInTripOrder() {
    let plan = Leftovers.orderPlan(left, cityKey: "porto", origin: nil)
    #expect(plan.request == nil)
    #expect(Leftovers.order(plan, answer: ["d"]) == ["d", "e"])
    let mixed = [leftStop("p", at: place(38.7, -9.1)), leftStop("q", at: nil), leftStop("r", at: place(38.8, -9.1))]
    let mixedPlan = Leftovers.orderPlan(mixed, cityKey: "lisbon", origin: nil)
    #expect(Leftovers.order(mixedPlan, answer: ["r", "p"]) == ["r", "p", "q"])
  }

  @Test func aSkippedStopComesBackUntilPutAway() {
    #expect(Leftovers.shown(.skipped, isComeBack: true, isNotNow: false) == .open)
    #expect(Leftovers.shown(.skipped, isComeBack: true, isNotNow: true) == .skipped)
    #expect(Leftovers.shown(.skipped, isComeBack: false, isNotNow: false) == .skipped)
    #expect(Leftovers.shown(.done, isComeBack: true, isNotNow: false) == .done)
    #expect(Leftovers.comeBackIDs(left, cityKey: "lisbon") == ["c"])
  }

  @Test func theEndIsSaidOnlyOnceTheWalkIsOver() {
    let porto = LeftoverCity(key: "porto", name: "Porto", count: 2)
    #expect(Leftovers.end(cityName: "Lisbon", statuses: [.done, .open], others: [], walkIsOver: false) == nil)
    #expect(Leftovers.end(cityName: "Lisbon", statuses: [], others: [], walkIsOver: true) == nil)
    #expect(
      Leftovers.end(cityName: "Lisbon", statuses: [.done, .done], others: [porto], walkIsOver: true)
        == LeftoverEnd(title: "All seen in Lisbon", next: porto))
    #expect(Leftovers.end(cityName: "Lisbon", statuses: [.done, .open], others: [], walkIsOver: true)?.title == "Done for now in Lisbon")
    #expect(Leftovers.end(cityName: "Lisbon", statuses: [.done, .skipped], others: [], walkIsOver: true)?.title == "Done for now in Lisbon")
  }

  @Test func theWalkDayForACity() {
    let day = WalkDay.leftovers(trip: trip, city: "porto", order: ["e", "d", "gone"])
    #expect(day.id == "trip:\(trip.id):left:porto")
    #expect(day.title == "Left to see · Porto")
    #expect(day.stops.map(\.id) == ["d"])
    #expect(day.withoutLocation == 1)
    #expect(day.tripID == trip.id)
    #expect(day.tripDayID == nil)
    #expect(day.leftCityKey == "porto")
    let bare = WalkDay.leftovers(trip: noCityTrip, city: "", order: ["x"])
    #expect(bare.leftCityKey?.isEmpty == true)
    #expect(bare.tripID == "t1")
    #expect(bare.title == "Left to see · Roads")
    #expect(WalkDay.from(trip: trip, day: trip.days[0]).leftCityKey == nil)
    #expect(WalkDay.from(trip: trip, day: trip.days[0]).tripDayID == "d3")
    #expect(Leftovers.cityKey(fromDayID: "left:porto") == "porto")
    #expect(Leftovers.cityKey(fromDayID: "d1") == nil)
    #expect(Leftovers.dayID("porto") == "left:porto")
  }

  @Test func eachStopKeepsItsOwnDaysCity() {
    let mixed = WalkDay.leftovers(trip: trip, city: "lisbon", order: ["f", "d"])
    #expect(mixed.stops.map(\.poi.city) == ["Lisbon", "Porto"])
  }
}
