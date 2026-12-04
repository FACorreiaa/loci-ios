import CoreLocation
import Foundation
import LociConnectProto
import Testing

@testable import loci

struct OriginPolicyTests {
  private typealias Fixtures = LiveDayFixtures

  private let hotel = LiveHotel(name: "Hotel Baixa", latitude: 38.7150, longitude: -9.1400)
  /// 0.01 of a degree south of the first stop: about 1.1 km.
  private let near = LocationFix.at(latitude: 38.7000, longitude: -9.1400)
  /// Porto: about 275 km from Lisbon.
  private let far = LocationFix.at(latitude: 41.1496, longitude: -8.6109)

  private func stops(_ list: [Loci_Trip_TripStop]? = nil) throws -> [LiveStop] {
    let stops = list ?? [Fixtures.stop("a"), Fixtures.stop("b", north: 1), Fixtures.stop("c", north: 2)]
    return try #require(LiveDayModel(trip: Fixtures.trip([Fixtures.day("d1", stops)]), dayID: "d1")).stops
  }

  // MARK: Default

  @Test func defaultIsMyLocationWhenNearTheDay() throws {
    let origin = try #require(OriginPolicy.resolve(explicit: nil, location: near, hotel: hotel, stops: try stops()))
    #expect(origin.choice == .myLocation)
    #expect(origin.latitude == 38.7000)
    #expect(!origin.isExplicit)
    #expect(origin.fallback == nil)
  }

  @Test func defaultIsTheHotelWhenFarDeniedOrLocating() throws {
    for location in [far, .denied, .locating] {
      let origin = try #require(OriginPolicy.resolve(explicit: nil, location: location, hotel: hotel, stops: try stops()))
      #expect(origin.choice == .hotel)
      #expect(origin.name == "Hotel Baixa")
      // Nobody asked for "my location", so there is nothing to explain.
      #expect(origin.fallback == nil)
    }
  }

  @Test func defaultIsTheFirstRouteStopWithoutAHotel() throws {
    let list = [
      Fixtures.stop("done", status: .done),
      Fixtures.stop("nowhere", north: nil),
      Fixtures.stop("first", north: 1),
      Fixtures.stop("next", north: 2),
    ]
    let origin = try #require(OriginPolicy.resolve(explicit: nil, location: .denied, hotel: nil, stops: try stops(list)))
    #expect(origin.choice == .stop(id: "first"))
    #expect(origin.stopID == "first")
  }

  @Test func thirtyKilometresIsMeasuredFromTheNearestStop() throws {
    // 0.25 of a degree is about 27.8 km from the first stop, further from the rest.
    let inside = LocationFix.at(latitude: 38.7100 - 0.25, longitude: -9.1400)
    let outside = LocationFix.at(latitude: 38.7100 - 0.29, longitude: -9.1400)
    #expect(OriginPolicy.resolve(explicit: nil, location: inside, hotel: hotel, stops: try stops())?.choice == .myLocation)
    #expect(OriginPolicy.resolve(explicit: nil, location: outside, hotel: hotel, stops: try stops())?.choice == .hotel)
  }

  @Test func nothingToStartFromIsNil() throws {
    let list = [Fixtures.stop("done", status: .done), Fixtures.stop("nowhere", north: nil)]
    #expect(OriginPolicy.resolve(explicit: nil, location: .denied, hotel: nil, stops: try stops(list)) == nil)
  }

  // MARK: Explicit

  @Test func anExplicitChoiceWinsOverTheDefault() throws {
    let all = try stops()
    let stop = try #require(OriginPolicy.resolve(explicit: .stop(id: "b"), location: near, hotel: hotel, stops: all))
    #expect(stop.choice == .stop(id: "b"))
    #expect(stop.isExplicit)

    #expect(OriginPolicy.resolve(explicit: .hotel, location: near, hotel: hotel, stops: all)?.choice == .hotel)

    let place = OriginChoice.place(name: "Cais do Sodré", latitude: 38.7060, longitude: -9.1440)
    let searched = try #require(OriginPolicy.resolve(explicit: place, location: near, hotel: hotel, stops: all))
    #expect(searched.name == "Cais do Sodré")
    #expect(searched.longitude == -9.1440)

    let point = OriginChoice.mapPoint(latitude: 38.72, longitude: -9.15)
    #expect(OriginPolicy.resolve(explicit: point, location: near, hotel: hotel, stops: all)?.choice == point)
  }

  @Test func aStoredStopThatWasRemovedFallsBackToTheDefault() throws {
    let origin = try #require(OriginPolicy.resolve(explicit: .stop(id: "removed"), location: near, hotel: hotel, stops: try stops()))
    #expect(origin.choice == .myLocation)
    #expect(!origin.isExplicit)

    // So does a hotel the trip no longer has.
    let noHotel = try #require(OriginPolicy.resolve(explicit: .hotel, location: .denied, hotel: nil, stops: try stops()))
    #expect(noHotel.choice == .stop(id: "a"))
  }

  @Test func explicitMyLocationSaysWhyItIsNotUsed() throws {
    let cases: [(LocationFix, OriginFallback)] = [(.denied, .denied), (far, .farAway), (.locating, .locating)]
    for (location, reason) in cases {
      let origin = try #require(OriginPolicy.resolve(explicit: .myLocation, location: location, hotel: hotel, stops: try stops()))
      #expect(origin.choice == .hotel)
      #expect(origin.fallback == reason)
      #expect(!origin.isExplicit)
    }
    let here = try #require(OriginPolicy.resolve(explicit: .myLocation, location: near, hotel: hotel, stops: try stops()))
    #expect(here.choice == .myLocation)
    #expect(here.isExplicit)
    #expect(here.fallback == nil)
  }

  @Test func aStartThatIsAStopIsNotVisitedTwice() throws {
    let all = try stops()
    let origin = try #require(OriginPolicy.resolve(explicit: .stop(id: "b"), location: .denied, hotel: nil, stops: all))
    let legs = LiveRoute.legs(origin: origin, stops: all)
    // Begins at b, then the rest in the day's order.
    #expect(legs.map(\.toStopID) == ["a", "c"])
    #expect(legs.first?.fromStopID == "b")
    #expect(legs.first?.from == RoutePoint(try #require(all[1].coordinate)))
  }
}

struct LiveRouteTests {
  private typealias Fixtures = LiveDayFixtures

  private func model(_ stops: [Loci_Trip_TripStop]) throws -> LiveDayModel {
    try #require(LiveDayModel(trip: Fixtures.trip([Fixtures.day("d1", stops)]), dayID: "d1"))
  }

  private let hotel = LiveHotel(name: "Hotel", latitude: 38.70, longitude: -9.14)

  @Test func runsFromTheStartThroughTheOpenStopsWithAPosition() throws {
    let day = try model([
      Fixtures.stop("a"),
      Fixtures.stop("done", north: 1, status: .done),
      Fixtures.stop("nowhere", north: nil),
      Fixtures.stop("b", north: 2),
      Fixtures.stop("skipped", north: 3, status: .skipped),
      Fixtures.stop("c", north: 4),
    ])
    let origin = OriginPolicy.resolve(explicit: .hotel, location: .denied, hotel: hotel, stops: day.stops)
    let legs = LiveRoute.legs(origin: origin, stops: day.stops)
    #expect(legs.map(\.toStopID) == ["a", "b", "c"])
    #expect(legs.map(\.fromStopID) == [nil, "a", "b"])
    // The route joins the neighbours of a stop it passes over.
    #expect(legs[1].from == legs[0].to)
    #expect(legs[0].from == RoutePoint(hotel.coordinate))
  }

  @Test func theDefaultFirstStopStartsTheRouteAtItself() throws {
    let day = try model([Fixtures.stop("a"), Fixtures.stop("b", north: 1), Fixtures.stop("c", north: 2)])
    let origin = OriginPolicy.resolve(explicit: nil, location: .denied, hotel: nil, stops: day.stops)
    #expect(LiveRoute.legs(origin: origin, stops: day.stops).map(\.toStopID) == ["b", "c"])
  }

  @Test func allStopsDoneLeavesNoRoute() throws {
    let day = try model([Fixtures.stop("a", status: .done), Fixtures.stop("b", north: 1, status: .skipped)])
    #expect(day.isAllDone)
    let origin = OriginPolicy.resolve(explicit: nil, location: .at(latitude: 38.70, longitude: -9.14), hotel: hotel, stops: day.stops)
    #expect(origin?.choice == .myLocation)
    #expect(LiveRoute.legs(origin: origin, stops: day.stops).isEmpty)
    #expect(LiveRoute.legs(origin: nil, stops: day.stops).isEmpty)
  }

  @Test func legsToADoubtfulStopAreMarked() throws {
    let day = try model([Fixtures.stop("a", check: .checked), Fixtures.stop("b", north: 1, check: .notFound), Fixtures.stop("c", north: 2)])
    let origin = OriginPolicy.resolve(explicit: .hotel, location: .denied, hotel: hotel, stops: day.stops)
    #expect(LiveRoute.legs(origin: origin, stops: day.stops).map(\.isDoubtful) == [false, true, false])
  }

  @Test func legKeysRoundToFiveDecimals() {
    let a = CLLocationCoordinate2D(latitude: 38.710001, longitude: -9.140004)
    let b = CLLocationCoordinate2D(latitude: 38.710004, longitude: -9.139996)
    let to = CLLocationCoordinate2D(latitude: 38.72, longitude: -9.14)
    #expect(LegKey(from: a, to: to, mode: .walk) == LegKey(from: b, to: to, mode: .walk))
    #expect(LegKey(from: a, to: to, mode: .walk) != LegKey(from: a, to: to, mode: .car))
    #expect(LegKey(from: a, to: to, mode: .walk) != LegKey(from: to, to: a, mode: .walk))
    let moved = CLLocationCoordinate2D(latitude: 38.71002, longitude: -9.14)
    #expect(LegKey(from: a, to: to, mode: .walk) != LegKey(from: moved, to: to, mode: .walk))
  }
}

@Suite(.serialized) struct OriginStoreTests {
  private func store() -> OriginStore {
    OriginStore(defaults: UserDefaults(suiteName: "live-day-origin-\(UUID().uuidString)") ?? .standard)
  }

  @Test func keepsStartAndModePerTripDay() {
    let store = store()
    #expect(store.preference(tripID: "t1", dayID: "d1") == LiveDayPreference(origin: nil, mode: .walk))

    store.save(LiveDayPreference(origin: .stop(id: "b"), mode: .bike), tripID: "t1", dayID: "d1")
    store.save(LiveDayPreference(origin: .place(name: "Café", latitude: 1, longitude: 2), mode: .transit), tripID: "t1", dayID: "d2")

    #expect(store.preference(tripID: "t1", dayID: "d1") == LiveDayPreference(origin: .stop(id: "b"), mode: .bike))
    #expect(store.preference(tripID: "t1", dayID: "d2").origin == .place(name: "Café", latitude: 1, longitude: 2))
    #expect(store.preference(tripID: "t2", dayID: "d1") == LiveDayPreference())
  }

  @Test func goingBackToTheDefaultForgetsTheStartButKeepsTheMode() {
    let store = store()
    store.save(LiveDayPreference(origin: .hotel, mode: .car), tripID: "t1", dayID: "d1")
    store.save(LiveDayPreference(origin: nil, mode: .car), tripID: "t1", dayID: "d1")
    #expect(store.preference(tripID: "t1", dayID: "d1") == LiveDayPreference(origin: nil, mode: .car))
  }

  @Test func keepsOnlyTheDaysTouchedLast() {
    let store = store()
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    for index in 0...OriginStore.limit {
      store.save(LiveDayPreference(mode: .car), tripID: "t", dayID: "d\(index)", now: start.addingTimeInterval(Double(index)))
    }
    #expect(store.preference(tripID: "t", dayID: "d0").mode == .walk)
    #expect(store.preference(tripID: "t", dayID: "d1").mode == .car)
    #expect(store.preference(tripID: "t", dayID: "d\(OriginStore.limit)").mode == .car)
  }
}
