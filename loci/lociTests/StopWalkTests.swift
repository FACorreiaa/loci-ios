import CoreLocation
import Foundation
import LociConnectProto
import SwiftProtobuf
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

// MARK: - Fix my day: the walk follows the trip (Task 9)

/// Porto as a saved trip: `t`, day `d`, stops a, b, c ~200 m apart going north.
private func portoStop(_ id: String, _ lat: Double, status: Loci_Trip_TripStopStatus = .open) -> Loci_Trip_TripStop {
  var stop = Loci_Trip_TripStop()
  stop.id = id
  stop.name = id.uppercased()
  stop.status = status
  stop.poi = poi(id.uppercased(), lat, -8.6100, id: id)
  return stop
}

private func portoTrip(
  id: String = "t",
  dayID: String = "d",
  _ statuses: [String: Loci_Trip_TripStopStatus] = [:],
  replacing: (old: String, new: String)? = nil,
  without: String? = nil
) -> Loci_Trip_TripDraft {
  var trip = Loci_Trip_TripDraft()
  trip.id = id
  trip.cityName = "Porto"
  trip.viewerRole = .owner
  var day = Loci_Trip_TripDay()
  day.id = dayID
  day.dayNumber = 1
  var stops: [Loci_Trip_TripStop] = []
  for (stopID, lat) in [("a", 41.1480), ("b", 41.1498), ("c", 41.1516)] where stopID != without {
    // A replacement is somewhere else: another place, ~1 km further north.
    let replaced = replacing?.old == stopID
    let id = replaced ? replacing?.new ?? stopID : stopID
    stops.append(portoStop(id, replaced ? lat + 0.01 : lat, status: statuses[id] ?? .open))
  }
  day.stops = stops
  trip.days = [day]
  return trip
}

/// The trip's ticks, read from a dictionary the test changes, as the day screen would keep them.
/// Like the day screen's store, it shows a trip the walk was rebuilt from at once (`adopt`).
@MainActor private final class Ticks {
  var statuses: [String: LiveStopStatus] = ["a": .open, "b": .open, "c": .open]
  /// Runs once inside the next mark, while it is in flight.
  var onMark: (() async -> Void)?
  var adopted: [Loci_Trip_TripDraft] = []

  func ticks() -> WalkTicks {
    var ticks = WalkTicks(tripID: "t", dayID: "d", accountID: "u1", status: { self.statuses[$0] }) { id, status in
      self.statuses[id] = status
      let hook = self.onMark
      self.onMark = nil
      await hook?()
    }
    ticks.adopt = { trip in
      self.adopted.append(trip)
      self.statuses = Dictionary(trip.days.flatMap(\.stops).map { ($0.id, LiveStopStatus($0.status)) }) { first, _ in first }
    }
    return ticks
  }
}

@MainActor struct StopWalkRebuildTests {
  private let portoDay = WalkDay.from(trip: portoTrip(), day: portoTrip().days[0])

  private func walk() -> StopWalk {
    let navigator = WalkNavigator(directions: { from, to in
      WalkNavigator.Leg(coordinates: [from, to], meters: WalkingRoute.distance(from, to), expectedTravelTime: 120)
    })
    return StopWalk(navigator: navigator, live: false, sessions: WalkSessionStore(defaults: UserDefaults(suiteName: "rebuild-\(UUID())") ?? .standard))
  }

  private func current(_ walk: StopWalk) -> String? { walk.stops.indices.contains(walk.index) ? walk.stops[walk.index].id : nil }

  /// Two accurate fixes at the stop: a trip walk's arrival.
  private func arrive(_ walk: StopWalk, at i: Int) async {
    let c = walk.stops[i].coordinate
    await walk.ingest(at(c.latitude, c.longitude))
    await walk.ingest(at(c.latitude, c.longitude))
  }

  @Test func aSkippedCurrentStopMovesTheWalkOn() async {
    let ticks = Ticks()
    let walk = walk()
    await walk.start(portoDay, from: origin, ticks: ticks.ticks())
    #expect(current(walk) == "a")

    ticks.statuses["a"] = .skipped
    await walk.rebuild(from: portoTrip(["a": .skipped]))
    #expect(current(walk) == "b")
    #expect(walk.phase == .walking)
    #expect(walk.navigator.destination?.name == "B")
  }

  @Test func aReplacedStopIsWalkedToByItsNewID() async {
    let ticks = Ticks()
    ticks.statuses["a"] = .done
    let walk = walk()
    await walk.start(portoDay, from: origin, ticks: ticks.ticks())
    #expect(current(walk) == "b")

    await walk.rebuild(from: portoTrip(["a": .done], replacing: (old: "b", new: "b2")))
    #expect(current(walk) == "b2")
    #expect(walk.phase == .walking)
    #expect(walk.stops.map(\.id) == ["a", "b2", "c"])
    #expect(walk.navigator.destination?.id == "b2")
  }

  @Test func theStopBeingWalkedToKeepsItsPlaceWhenAnotherIsSkipped() async {
    let ticks = Ticks()
    ticks.statuses["a"] = .done
    let walk = walk()
    await walk.start(portoDay, from: origin, ticks: ticks.ticks())
    await walk.jump(to: 2)
    #expect(current(walk) == "c")

    ticks.statuses["b"] = .skipped
    await walk.rebuild(from: portoTrip(["a": .done, "b": .skipped]))
    #expect(current(walk) == "c")
    #expect(walk.phase == .walking)

    // A stop taken out before it: c is still walked to, at its new place.
    await walk.rebuild(from: portoTrip(["a": .done], without: "b"))
    #expect(current(walk) == "c")
    #expect(walk.index == 1)
    #expect(walk.phase == .walking)
    #expect(walk.navigator.destination?.name == "C")
  }

  @Test func anotherTripsFixLeavesTheWalkAlone() async {
    let ticks = Ticks()
    let walk = walk()
    await walk.start(portoDay, from: origin, ticks: ticks.ticks())

    await walk.rebuild(from: portoTrip(id: "other", ["a": .skipped], without: "b"))
    #expect(walk.day == portoDay)
    #expect(walk.stops.map(\.id) == ["a", "b", "c"])
    #expect(current(walk) == "a")
    #expect(walk.phase == .walking)

    // The same trip, but a fix to another of its days.
    var both = portoTrip()
    both.days.append(portoTrip(dayID: "d2", ["a": .skipped], without: "b").days[0])
    await walk.rebuild(from: both)
    #expect(walk.stops.map(\.id) == ["a", "b", "c"])
    #expect(current(walk) == "a")
    #expect(walk.phase == .walking)

    // The same trip without the walk's day: nothing to follow.
    await walk.rebuild(from: portoTrip(dayID: "d2", ["a": .skipped], without: "b"))
    #expect(walk.stops.map(\.id) == ["a", "b", "c"])
    #expect(current(walk) == "a")
    #expect(walk.phase == .walking)
  }

  /// After a rebuild, a stop the day screen no longer has (deleted where no rebuild runs) is still gone.
  @Test func aStopTheTicksLoseAfterARebuildIsStillGone() async {
    let ticks = Ticks()
    let walk = walk()
    await walk.start(portoDay, from: origin, ticks: ticks.ticks())
    await walk.rebuild(from: portoTrip())

    ticks.statuses["c"] = nil
    ticks.statuses["b"] = .done
    #expect(walk.upcoming == nil)
  }

  @Test func aDoneTickDoesNotMoveTheWalk() async {
    let ticks = Ticks()
    ticks.statuses["a"] = .done
    let walk = walk()
    await walk.start(portoDay, from: origin, ticks: ticks.ticks())
    #expect(current(walk) == "b")

    ticks.statuses["b"] = .done
    await walk.rebuild(from: portoTrip(["a": .done, "b": .done]))
    #expect(walk.index == 1)
    #expect(walk.phase == .walking)
  }

  /// Arrived at b with "Done?" showing, then "This is closed": the question goes.
  @Test func aSkippedStopOnOfferIsNoLongerOffered() async {
    let ticks = Ticks()
    ticks.statuses["a"] = .done
    let walk = walk()
    await walk.start(portoDay, from: origin, ticks: ticks.ticks())
    let b = portoDay.stops[1].coordinate
    await walk.ingest(at(b.latitude, b.longitude))
    await walk.ingest(at(b.latitude, b.longitude))
    #expect(walk.phase == .arrived)
    #expect(walk.isOffered(1))

    ticks.statuses["b"] = .skipped
    await walk.rebuild(from: portoTrip(["a": .done, "b": .skipped]))
    #expect(!walk.isOffered(1))
    #expect(walk.phase == .arrived)
    #expect(walk.upcoming == 2)
    #expect(walk.navigator.destination?.name == "C")
  }

  /// Arrived at b with "Done?" showing, and the fix replaced b: walk to its replacement.
  @Test func aReplacedStopOnOfferIsLeftForItsReplacement() async {
    let ticks = Ticks()
    ticks.statuses["a"] = .done
    let walk = walk()
    await walk.start(portoDay, from: origin, ticks: ticks.ticks())
    let b = portoDay.stops[1].coordinate
    await walk.ingest(at(b.latitude, b.longitude))
    await walk.ingest(at(b.latitude, b.longitude))
    #expect(walk.isOffered(1))

    await walk.rebuild(from: portoTrip(["a": .done], replacing: (old: "b", new: "b2")))
    #expect(!walk.isOffered(1))
    #expect(current(walk) == "b2")
    #expect(walk.phase == .walking)
    #expect(walk.navigator.destination?.id == "b2")
  }

  /// A walk with no ticks (opened from the editor) reads SKIPPED and DONE from the trip.
  @Test func aWalkWithoutTicksSettlesWhatTheTripSettled() async {
    let walk = walk()
    await walk.start(portoDay, from: origin)
    #expect(current(walk) == "a")

    await walk.rebuild(from: portoTrip(["a": .skipped, "b": .done]))
    #expect(current(walk) == "c")
    #expect(walk.phase == .walking)

    // Same ids and the stop being walked to still open: the walk stays, but a
    // stop the trip skipped is not offered next.
    let other = self.walk()
    await other.start(portoDay, from: origin)
    await other.rebuild(from: portoTrip(["b": .skipped]))
    #expect(current(other) == "a")
    await other.ingest(at(41.1480, -8.6100))
    #expect(other.phase == .arrived)
    #expect(other.upcoming == 2)
  }

  @Test func aFinishedOrIdleWalkIsNotRebuilt() async {
    let walk = walk()
    await walk.rebuild(from: portoTrip(["a": .skipped]))
    #expect(walk.day == nil)
    #expect(walk.phase == .idle)
  }

  @Test func remapFollowsEachStopByID() {
    let old = portoDay.stops
    let new = WalkDay.from(trip: portoTrip(replacing: (old: "a", new: "a2")), day: portoTrip(replacing: (old: "a", new: "a2")).days[0]).stops
    #expect(StopWalk.remap([0, 1, 2], from: old, to: new) == [1, 2])
    let without = WalkDay.from(trip: portoTrip(without: "b"), day: portoTrip(without: "b").days[0]).stops
    #expect(StopWalk.remap([0, 2], from: old, to: without) == [0, 1])
    #expect(StopWalk.remap([7], from: old, to: without).isEmpty)
  }
}

// MARK: - Fix round 1: the store follows the walk, and a mark in flight

extension StopWalkRebuildTests {
  /// Arrived at b and answered, with c left: a fix elsewhere replaces c with c2.
  @Test func aReplacedNextStopIsOfferedAndTheWalkGoesOn() async {
    let ticks = Ticks()
    ticks.statuses["a"] = .done
    let walk = walk()
    await walk.start(portoDay, from: origin, ticks: ticks.ticks())
    await arrive(walk, at: 1)
    await walk.answer(done: true)
    #expect(walk.upcoming == 2)

    await walk.rebuild(from: portoTrip(["a": .done, "b": .done], replacing: (old: "c", new: "c2")))
    #expect(ticks.adopted.count == 1)
    #expect(walk.phase == .arrived)
    #expect(walk.upcoming == 2)
    #expect(walk.stops[2].id == "c2")
    #expect(walk.navigator.destination?.id == "c2")
  }

  /// Undo puts back the stop a fix replaced: it is the next stop again.
  @Test func aStopAnUndoRestoresIsOffered() async {
    let ticks = Ticks()
    ticks.statuses["a"] = .done
    let walk = walk()
    await walk.start(portoDay, from: origin, ticks: ticks.ticks())
    await arrive(walk, at: 1)
    await walk.answer(done: true)
    await walk.rebuild(from: portoTrip(["a": .done, "b": .done], replacing: (old: "c", new: "c2")))

    await walk.rebuild(from: portoTrip(["a": .done, "b": .done]))
    #expect(walk.phase == .arrived)
    #expect(walk.upcoming == 2)
    #expect(walk.stops[2].id == "c")
    #expect(walk.navigator.destination?.id == "c")
  }

  /// A fix skips b while the walk heads for a; the ticks are never told by hand.
  @Test func aStopTheFixSkippedIsNotWalkedTo() async {
    let ticks = Ticks()
    let walk = walk()
    await walk.start(portoDay, from: origin, ticks: ticks.ticks())
    await walk.rebuild(from: portoTrip(["b": .skipped]))
    #expect(current(walk) == "a")

    await arrive(walk, at: 0)
    await walk.answer(done: true)
    #expect(walk.upcoming == 2)
  }

  /// R16: arrived, and the next stop is skipped with every id the same: the preview moves on.
  @Test func arrivedAndTheNextStopSkippedPreviewsTheOneAfter() async {
    let ticks = Ticks()
    let walk = walk()
    await walk.start(portoDay, from: origin, ticks: ticks.ticks())
    await arrive(walk, at: 0)
    #expect(walk.upcoming == 1)
    #expect(walk.navigator.destination?.name == "B")

    await walk.rebuild(from: portoTrip(["b": .skipped]))
    #expect(walk.phase == .arrived)
    #expect(walk.upcoming == 2)
    #expect(walk.navigator.destination?.name == "C")

    // Nothing left after it: the stop on offer still holds the walk.
    await walk.rebuild(from: portoTrip(["b": .skipped, "c": .skipped]))
    #expect(walk.upcoming == nil)
    #expect(walk.phase == .arrived)
    #expect(walk.isOffered(0))
  }

  /// Done on c while a fix takes a out: the walk files c, never another stop or past the end.
  @Test func aRebuildDuringADoneKeepsTheStopAnswered() async {
    let ticks = Ticks()
    ticks.statuses["a"] = .done
    ticks.statuses["b"] = .done
    let walk = walk()
    await walk.start(portoDay, from: origin, ticks: ticks.ticks())
    await arrive(walk, at: 2)
    #expect(walk.isOffered(2))

    ticks.onMark = { await walk.rebuild(from: portoTrip(["b": .done, "c": .done], without: "a")) }
    await walk.answer(done: true)
    #expect(walk.stops.map(\.id) == ["b", "c"])
    #expect(ticks.statuses["c"] == .done)
    #expect(walk.phase == .done)
  }

  /// A jump back to a skipped c while a fix takes a out: the walk heads for c where it now is.
  @Test func aRebuildDuringAJumpWalksToTheStopChosen() async {
    let ticks = Ticks()
    ticks.statuses["c"] = .skipped
    let walk = walk()
    await walk.start(portoDay, from: origin, ticks: ticks.ticks())

    ticks.onMark = { await walk.rebuild(from: portoTrip(["c": .open], without: "a")) }
    await walk.jump(to: 2)
    #expect(walk.stops.map(\.id) == ["b", "c"])
    #expect(current(walk) == "c")
    #expect(walk.phase == .walking)
    #expect(walk.navigator.destination?.name == "C")
  }
}

// MARK: - Fix my day on the walk screen (Task 9)

@MainActor struct WalkFixDayTests {
  private let now = Date()

  private func dated(_ trip: Loci_Trip_TripDraft, daysFromNow offset: Int = 0, travel: Bool = false) -> Loci_Trip_TripDraft {
    var trip = trip
    let when = now.addingTimeInterval(TimeInterval(offset * 86_400))
    trip.days[0].date = Google_Protobuf_Timestamp(date: DayTimeline.utcMidnight(ofDayContaining: when) ?? when)
    trip.days[0].travelDay = travel
    return trip
  }

  private func ticks(_ trip: Loci_Trip_TripDraft, dayID: String = "d", host: Bool = true) -> WalkTicks {
    var ticks = WalkTicks(tripID: trip.id, dayID: dayID, accountID: "u1", status: { _ in .open }, mark: { _, _ in })
    ticks.trip = { trip }
    if host {
      ticks.fixHost = FixDayHost(
        tripID: trip.id,
        dayID: dayID,
        trip: { trip },
        isOffline: { false },
        recentReading: { nil },
        flush: {},
        adopt: { _, _ in }
      )
    }
    return ticks
  }

  private var tripDay: WalkDay { WalkDay.from(trip: portoTrip(), day: portoTrip().days[0]) }

  @Test func aSavedItineraryDayShowsNoChips() {
    let sessionDay = WalkDay(id: "session:s1:1", title: "Day 1", stops: [], withoutLocation: 0)
    #expect(WalkDayView.fixDay(for: sessionDay, ticks: nil) == nil)
    #expect(WalkDayView.fixDay(for: tripDay, ticks: nil) == nil)  // opened from the editor: no ticks
    #expect(WalkDayView.fixDay(for: sessionDay, ticks: ticks(dated(portoTrip()))) == nil)
  }

  @Test func aTripWalkWithTicksFindsItsDay() throws {
    let trip = dated(portoTrip())
    let day = try #require(WalkDayView.fixDay(for: tripDay, ticks: ticks(trip)))
    #expect(day.id == "d")
    #expect(FixDayGate.role(trip: trip, day: day, switchOn: true, now: now) == .owner)
  }

  @Test func ticksWithoutAHostOrForAnotherDayFindNothing() {
    let trip = dated(portoTrip())
    #expect(WalkDayView.fixDay(for: tripDay, ticks: ticks(trip, host: false)) == nil)
    #expect(WalkDayView.fixDay(for: tripDay, ticks: ticks(trip, dayID: "d2")) == nil)
    #expect(WalkDayView.fixDay(for: tripDay, ticks: ticks(dated(portoTrip(id: "other")))) == nil)
  }

  /// The walk only finds the day: "today" is the gate's call, so these render nothing.
  @Test func aTravelDayOrADayNotTodayHasNoRole() throws {
    let travel = dated(portoTrip(), travel: true)
    let travelDay = try #require(WalkDayView.fixDay(for: tripDay, ticks: ticks(travel)))
    #expect(FixDayGate.role(trip: travel, day: travelDay, switchOn: true, now: now) == nil)

    let tomorrow = dated(portoTrip(), daysFromNow: 1)
    let tomorrowDay = try #require(WalkDayView.fixDay(for: tripDay, ticks: ticks(tomorrow)))
    #expect(FixDayGate.role(trip: tomorrow, day: tomorrowDay, switchOn: true, now: now) == nil)
  }
}
