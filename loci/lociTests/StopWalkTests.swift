import CoreLocation
import Foundation
import LociConnectProto
import Testing

@testable import loci

private func poi(_ name: String, _ lat: Double, _ lon: Double, id: String = "") -> Loci_Poi_POIDetailedInfo {
  var poi = Loci_Poi_POIDetailedInfo()
  poi.id = id.isEmpty ? name : id
  poi.name = name
  poi.latitude = lat
  poi.longitude = lon
  return poi
}

private func tripStop(_ name: String, _ lat: Double?, _ lon: Double?) -> Loci_Trip_TripStop {
  var stop = Loci_Trip_TripStop()
  stop.id = "s-\(name)"
  stop.name = name
  if let lat, let lon { stop.poi = poi(name, lat, lon) }
  return stop
}

struct WalkDayTests {
  @Test func tripDayKeepsOrderAndSkipsStopsWithoutALocation() {
    var trip = Loci_Trip_TripDraft()
    trip.id = "t1"
    trip.cityName = "Lisbon"
    var day = Loci_Trip_TripDay()
    day.id = "d2"
    day.dayNumber = 2
    day.cityName = "Sintra"
    day.stops = [
      tripStop("Pena", 38.7876, -9.3906),
      tripStop("No pin", nil, nil),
      tripStop("Null Island", 0, 0),
      tripStop("Quinta", 38.7963, -9.3960),
    ]

    let walk = WalkDay.from(trip: trip, day: day)

    #expect(walk.id == "trip:t1:d2")
    #expect(walk.title == "Day 2 · Sintra")
    #expect(walk.stops.map(\.name) == ["Pena", "Quinta"])
    #expect(walk.withoutLocation == 2)
    #expect(walk.stops[0].coordinate.latitude == 38.7876)
  }

  /// A place pasted from a map link has its own pin and no stored place.
  @Test func aStopWithOnlyItsOwnPinIsWalkedTo() {
    var trip = Loci_Trip_TripDraft()
    trip.id = "t1"
    trip.cityName = "Barcelona"
    var day = Loci_Trip_TripDay()
    day.id = "d1"
    day.dayNumber = 1
    var pasted = tripStop("Bar Cugat", nil, nil)
    pasted.latitude = 41.4
    pasted.longitude = 2.17
    var noStoredPin = tripStop("Casa Milà", 0, 0)
    noStoredPin.latitude = 41.3953
    noStoredPin.longitude = 2.1619
    day.stops = [tripStop("Sagrada Família", 41.4036, 2.1744), pasted, noStoredPin]

    let walk = WalkDay.from(trip: trip, day: day)

    #expect(walk.stops.map(\.name) == ["Sagrada Família", "Bar Cugat", "Casa Milà"])
    #expect(walk.withoutLocation == 0)
    // Directions and the arrival read the place, so it needs the pin too.
    #expect(walk.stops[1].poi.latitude == 41.4 && walk.stops[1].poi.longitude == 2.17)
    #expect(walk.stops[1].poi.name == "Bar Cugat")
    #expect(walk.stops[2].poi.latitude == 41.3953 && walk.stops[2].poi.id == "Casa Milà")
  }

  /// The stop's own pin is the one the server keeps right; same as on the web.
  @Test func aStopsOwnPinWinsOverItsPlace() {
    var stop = tripStop("Casa Milà", 41.0, 2.0)
    stop.latitude = 41.3953
    stop.longitude = 2.1619
    let place = DayTimeline.place(of: stop)
    #expect(place?.latitude == 41.3953 && place?.longitude == 2.1619)
  }

  /// A visit without a city is dropped, and stored places often carry none.
  @MainActor @Test func aWalkedStopKnowsItsCity() {
    var trip = Loci_Trip_TripDraft()
    trip.id = "t1"
    trip.cityName = "Barcelona"
    var day = Loci_Trip_TripDay()
    day.id = "d1"
    var known = tripStop("Dalí Museum", 42.268, 2.9597)
    known.poi.city = "Figueres"
    day.stops = [tripStop("Sagrada Família", 41.4036, 2.1744), known]

    #expect(WalkDay.from(trip: trip, day: day).stops.map { SpotVisit($0.poi).cityName } == ["Barcelona", "Figueres"])
    day.cityName = "Girona"
    #expect(WalkDay.from(trip: trip, day: day).stops.map { SpotVisit($0.poi).cityName } == ["Girona", "Figueres"])
  }

  @Test func tripDayInTheTripsOwnCityHasNoCitySuffix() {
    var trip = Loci_Trip_TripDraft()
    trip.id = "t1"
    trip.cityName = "Lisbon"
    var day = Loci_Trip_TripDay()
    day.id = "d1"
    day.dayNumber = 1
    day.cityName = "Lisbon"
    #expect(WalkDay.from(trip: trip, day: day).title == "Day 1")
  }

  @MainActor @Test func dayGroupBecomesAWalkDay() {
    let group = DayGroup(number: 2, stops: [poi("A", 41.14, -8.61), poi("B", 0, 0), poi("C", 41.15, -8.62)])
    let walk = WalkDay.from(group: group, sessionId: "s9", cityName: "Porto")
    #expect(walk.stops.allSatisfy { SpotVisit($0.poi).cityName == "Porto" })
    #expect(walk.id == "session:s9:2")
    #expect(walk.title == "Day 2 · Porto")
    #expect(walk.stops.map(\.name) == ["A", "C"])
    #expect(walk.withoutLocation == 1)
  }
}

struct WalkCardTests {
  @Test func routeTextLeadsWithTheStopProgress() {
    let state = NearbyWalkAttributes.ContentState(
      steps: 1,
      distanceMeters: 1,
      placesNearby: 0,
      destinationName: "Café X",
      destinationMeters: 400,
      etaSeconds: 300,
      stopProgress: "3 of 6"
    )
    #expect(state.routeText == "3 of 6 · Café X · 400 m · 5 min")
    #expect(NearbyWalkAttributes.ContentState(steps: 0, distanceMeters: 0, placesNearby: 0).routeText == nil)
  }

  @Test func olderPayloadsStillDecode() throws {
    let state = #"{"steps":3,"distanceMeters":2,"placesNearby":1}"#
    let decoded = try JSONDecoder().decode(NearbyWalkAttributes.ContentState.self, from: Data(state.utf8))
    #expect(decoded.stopProgress == nil)
    let attributes = #"{"startedAt":0,"radiusKm":5}"#
    #expect(try JSONDecoder().decode(NearbyWalkAttributes.self, from: Data(attributes.utf8)).title == nil)
  }
}

private func at(_ lat: Double, _ lon: Double) -> CLLocation {
  CLLocation(
    coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lon),
    altitude: 0,
    horizontalAccuracy: 5,
    verticalAccuracy: 5,
    timestamp: Date()
  )
}

private func stop(_ name: String, _ lat: Double, _ lon: Double) -> WalkStop {
  WalkStop(id: name, name: name, poi: poi(name, lat, lon), coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lon))
}

/// Porto, three stops ~200 m apart going north.
private let porto = WalkDay(
  id: "trip:t:d",
  title: "Day 1",
  stops: [stop("A", 41.1480, -8.6100), stop("B", 41.1498, -8.6100), stop("C", 41.1516, -8.6100)],
  withoutLocation: 0
)
private let origin = CLLocationCoordinate2D(latitude: 41.1460, longitude: -8.6100)

@MainActor struct StopWalkTests {
  /// Straight two-point routes, so arrival is purely geometric.
  private func walk() -> StopWalk {
    let navigator = WalkNavigator(directions: { from, to in
      WalkNavigator.Leg(coordinates: [from, to], meters: WalkingRoute.distance(from, to), expectedTravelTime: 120)
    })
    return StopWalk(navigator: navigator, live: false)
  }

  @Test func startsWalkingToTheFirstStop() async {
    let walk = walk()
    await walk.start(porto, from: origin)
    #expect(walk.phase == .walking)
    #expect(walk.index == 0)
    #expect(walk.navigator.isNavigating)
    #expect(walk.navigator.destination?.name == "A")
    #expect(walk.progressText == "1 of 3")
    #expect(walk.isWalking(key: "trip:t:d"))
    #expect(!walk.isWalking(key: "trip:t:other"))
  }

  @Test func arrivingPausesAndPreviewsTheNextStop() async {
    let walk = walk()
    await walk.start(porto, from: origin)
    await walk.ingest(at(41.1480, -8.6100))
    #expect(walk.phase == .arrived)
    #expect(walk.visited == [0])
    #expect(walk.upcoming == 1)
    #expect(!walk.navigator.isNavigating)
    #expect(walk.navigator.destination?.name == "B")  // preview, not following
    #expect(walk.navigator.leg != nil)

    await walk.walkToNext()
    #expect(walk.phase == .walking)
    #expect(walk.index == 1)
    #expect(walk.navigator.isNavigating)
  }

  @Test func skipJumpsOverTheNextStopAndSkippingTheLastEndsTheDay() async {
    let walk = walk()
    await walk.start(porto, from: origin)
    await walk.ingest(at(41.1480, -8.6100))
    await walk.skip()
    #expect(walk.skipped == [1])
    #expect(walk.phase == .arrived)
    #expect(walk.upcoming == 2)
    #expect(walk.navigator.destination?.name == "C")
    await walk.skip()
    #expect(walk.phase == .done)
    #expect(walk.navigator.remaining.isEmpty)
    #expect(walk.summary.visited == 1)
    #expect(walk.summary.skipped == 2)
  }

  @Test func jumpWalksToAnyStopAndUnskipsIt() async {
    let walk = walk()
    await walk.start(porto, from: origin)
    await walk.ingest(at(41.1480, -8.6100))
    await walk.skip()
    await walk.jump(to: 1)
    #expect(walk.phase == .walking)
    #expect(walk.index == 1)
    #expect(walk.skipped.isEmpty)
    #expect(walk.navigator.destination?.name == "B")
  }

  @Test func arrivingAtTheLastUnvisitedStopFinishesTheDay() async {
    let walk = walk()
    await walk.start(porto, from: origin)
    await walk.ingest(at(41.1480, -8.6100))
    await walk.walkToNext()
    await walk.ingest(at(41.1498, -8.6100))
    await walk.walkToNext()
    await walk.ingest(at(41.1516, -8.6100))
    #expect(walk.phase == .done)
    #expect(walk.upcoming == nil)
    #expect(walk.summary.visited == 3)
  }

  // Review Focus 1
  @Test func startingOnTopOfStopOneArrivesOnTheFirstFix() async {
    let walk = walk()
    let onA = CLLocationCoordinate2D(latitude: 41.1480, longitude: -8.6100)
    await walk.start(porto, from: onA)
    await walk.ingest(at(41.1480, -8.6100))
    #expect(walk.phase == .arrived)
    #expect(walk.upcoming == 1)
  }

  // Review Focus 2
  @Test func aOneStopDayGoesStraightToDone() async {
    let walk = walk()
    let one = WalkDay(id: "x", title: "Day 1", stops: [porto.stops[0]], withoutLocation: 0)
    await walk.start(one, from: origin)
    await walk.ingest(at(41.1480, -8.6100))
    #expect(walk.phase == .done)
  }

  // Review Focus 4
  @Test func twoStopsInTheSameSpotArriveOneAfterTheOther() async {
    let walk = walk()
    let twin = WalkDay(id: "y", title: "Day 1", stops: [stop("Market", 41.1480, -8.6100), stop("Café", 41.1480, -8.6100)], withoutLocation: 0)
    await walk.start(twin, from: origin)
    await walk.ingest(at(41.1480, -8.6100))
    #expect(walk.phase == .arrived)
    await walk.walkToNext()
    await walk.ingest(at(41.1480, -8.6100))
    #expect(walk.phase == .done)
    #expect(walk.visited == [0, 1])
  }

  @Test func endResetsEverything() async {
    let walk = walk()
    await walk.start(porto, from: origin)
    await walk.end()
    #expect(walk.phase == .idle)
    #expect(walk.day == nil)
    #expect(!walk.navigator.isNavigating)
    #expect(!walk.isWalking(key: "trip:t:d"))
  }

  // Final review #1: a fix that arrived before following began must still count.
  @Test func aFixFromBeforeTheStartCountsAsArrival() async {
    let walk = walk()
    await walk.ingest(at(41.1480, -8.6100))  // standing on A, nothing walking yet
    await walk.start(porto, from: origin)
    #expect(walk.phase == .arrived)
    #expect(walk.visited == [0])
  }

  // Final review #1: the next stop in the same spot arrives without another fix.
  @Test func walkingToAStopYouAreAlreadyAtArrivesAtOnce() async {
    let walk = walk()
    let twin = WalkDay(id: "y", title: "Day 1", stops: [stop("Market", 41.1480, -8.6100), stop("Café", 41.1480, -8.6100)], withoutLocation: 0)
    await walk.start(twin, from: origin)
    await walk.ingest(at(41.1480, -8.6100))
    await walk.walkToNext()
    #expect(walk.phase == .done)
  }

  // Final review #4: a finished day stays finished.
  @Test func jumpingFromAFinishedDayDoesNothing() async {
    let walk = walk()
    let one = WalkDay(id: "x", title: "Day 1", stops: [porto.stops[0]], withoutLocation: 0)
    await walk.start(one, from: origin)
    await walk.ingest(at(41.1480, -8.6100))
    await walk.jump(to: 0)
    #expect(walk.phase == .done)
  }

  // Final review #7: after jumping back to a skipped stop, "next" is not a stop already visited.
  @Test func nextNeverSendsYouBackToAVisitedStop() async {
    let walk = walk()
    let five = WalkDay(
      id: "five",
      title: "Day 1",
      stops: (0..<5).map { stop("S\($0)", 41.1480 + Double($0) * 0.0018, -8.6100) },
      withoutLocation: 0
    )
    func arriveAt(_ i: Int) async { await walk.ingest(at(41.1480 + Double(i) * 0.0018, -8.6100)) }
    await walk.start(five, from: origin)
    await arriveAt(0)
    await walk.walkToNext()
    await arriveAt(1)
    await walk.skip()  // skip S2
    await walk.walkToNext()
    await arriveAt(3)
    await walk.jump(to: 2)
    await arriveAt(2)
    #expect(walk.upcoming == 4)
  }

  // Final review #7: stops passed over by a forward jump are still offered later.
  @Test func stopsPassedOverByAJumpComeBackAtTheEnd() async {
    let walk = walk()
    await walk.start(porto, from: origin)
    await walk.jump(to: 2)
    await walk.ingest(at(41.1516, -8.6100))
    #expect(walk.phase == .arrived)
    #expect(walk.upcoming == 0)
  }

  @Test func lockScreenStateFollowsThePhase() {
    let walking = StopWalk.contentState(phase: .walking, stopName: "B", progress: "2 of 3", meters: 400, eta: 300, steps: 900, walked: 700)
    #expect(walking.routeText == "2 of 3 · B · 400 m · 5 min")
    #expect(walking.steps == 900)
    let arrived = StopWalk.contentState(phase: .arrived, stopName: "B", progress: "2 of 3", meters: nil, eta: nil, steps: 900, walked: 700)
    #expect(arrived.routeText == "2 of 3 · At B")
    let done = StopWalk.contentState(phase: .done, stopName: nil, progress: "3 of 3", meters: nil, eta: nil, steps: 900, walked: 700)
    #expect(done.routeText == "Day walked")
  }

  @Test func nextIndexPassesOverSettledStopsAndWrapsAround() {
    #expect(StopWalk.nextIndex(after: 0, count: 4, settled: [0, 1, 2]) == 3)
    #expect(StopWalk.nextIndex(after: 2, count: 3, settled: [0, 1, 2]) == nil)
    #expect(StopWalk.nextIndex(after: -1, count: 2, settled: [0]) == 1)
    #expect(StopWalk.nextIndex(after: 2, count: 4, settled: [2, 3]) == 0)
  }
}

struct WalkMapLayerTests {
  @Test func movingMeansGPSSpeedOrARecentStep() {
    let now = Date(timeIntervalSince1970: 100)
    #expect(WalkMapLayer.isMoving(speed: 0.5, lastStepAt: .distantPast, now: now))
    #expect(WalkMapLayer.isMoving(speed: nil, lastStepAt: now.addingTimeInterval(-2), now: now))
    #expect(!WalkMapLayer.isMoving(speed: 0.1, lastStepAt: now.addingTimeInterval(-4), now: now))
    #expect(!WalkMapLayer.isMoving(speed: -1, lastStepAt: .distantPast, now: now))
  }
}

struct SavedItineraryWalkTests {
  @Test func eachDayWithAPlaceBecomesAWalkDay() {
    var state = SearchState()
    state.sessionId = "s1"
    state.cityName = "Porto"
    state.destination = .itinerary
    var a = poi("A", 41.14, -8.61)
    a.day = 1
    var b = poi("B", 41.15, -8.62)
    b.day = 2
    var c = poi("C", 0, 0)
    c.day = 3
    state.generalPOIs = [a, b, c]

    let days = WalkDay.days(from: state)

    #expect(days.map(\.title) == ["Day 1 · Porto", "Day 2 · Porto"])
    #expect(days.map(\.id) == ["session:s1:1", "session:s1:2"])
  }
}
