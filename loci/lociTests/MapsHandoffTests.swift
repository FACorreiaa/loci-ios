import CoreLocation
import Foundation
import LociConnectProto
import MapKit
import Testing

@testable import loci

struct MapsHandoffTests {
  private typealias Fixtures = LiveDayFixtures

  /// `count` open stops, s0 at 38.71, each 0.01 of a degree north of the last.
  private func stops(_ count: Int) throws -> [LiveStop] {
    let list = (0..<count).map { Fixtures.stop("s\($0)", north: Double($0)) }
    return try #require(LiveDayModel(trip: Fixtures.trip([Fixtures.day("d1", list)]), dayID: "d1")).stops
  }

  private func origin(_ choice: OriginChoice, _ stops: [LiveStop]) -> ResolvedOrigin? {
    let hotel = LiveHotel(name: "Hotel Baixa", latitude: 38.7, longitude: -9.15)
    return OriginPolicy.resolve(explicit: choice, location: .at(latitude: 38.705, longitude: -9.14), hotel: hotel, stops: stops)
  }

  private func query(_ url: URL) -> [String: String] {
    let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
    return Dictionary(items.map { ($0.name, $0.value ?? "") }) { first, _ in first }
  }

  private func pair(_ stop: LiveStop) -> String {
    "\(stop.coordinate?.latitude ?? 0),\(stop.coordinate?.longitude ?? 0)"
  }

  @Test func sendsOriginDestinationWaypointsAndMode() throws {
    let stops = try stops(3)
    let link = try #require(MapsHandoff.google(origin: origin(.hotel, stops), stops: stops, mode: .walk, surface: .app))
    let query = query(link.url)

    #expect(link.url.absoluteString.hasPrefix("https://www.google.com/maps/dir/?api=1&"))
    #expect(query["origin"] == "38.7,-9.15")
    #expect(query["destination"] == pair(stops[2]))
    #expect(query["waypoints"] == "\(pair(stops[0]))|\(pair(stops[1]))")
    #expect(query["travelmode"] == "walking")
    #expect(link.stopsSent == 3)
    #expect(link.note == nil)
  }

  @Test func leavesTheOriginOutWhenTheStartIsMyLocation() throws {
    let stops = try stops(2)
    let start = origin(.myLocation, stops)
    #expect(start?.isMyLocation == true)
    let link = try #require(MapsHandoff.google(origin: start, stops: stops, mode: .car, surface: .app))
    #expect(query(link.url)["origin"] == nil)
    #expect(query(link.url)["travelmode"] == "driving")
  }

  @Test func aStartThatIsAStopIsTheOriginAndNotAWaypoint() throws {
    let stops = try stops(3)
    let start = origin(.stop(id: "s1"), stops)
    let rest = LiveRoute.destinations(origin: start, stops: stops)
    let link = try #require(MapsHandoff.google(origin: start, stops: rest, mode: .bike, surface: .app))
    #expect(query(link.url)["origin"] == pair(stops[1]))
    #expect(query(link.url)["waypoints"] == pair(stops[0]))
    #expect(query(link.url)["destination"] == pair(stops[2]))
    #expect(query(link.url)["travelmode"] == "bicycling")
  }

  @Test func aMobileBrowserTakesThreeWaypointsAndSaysSo() throws {
    let stops = try stops(7)
    let link = try #require(MapsHandoff.google(origin: origin(.hotel, stops), stops: stops, mode: .walk, surface: .mobileBrowser))
    // Three waypoints and a destination: the next four stops.
    #expect(query(link.url)["waypoints"]?.split(separator: "|").count == 3)
    #expect(query(link.url)["destination"] == pair(stops[3]))
    #expect(link.stopsSent == 4)
    #expect(link.stopsLeftOut == 3)
    #expect(link.note == "Opens the next 4 stops")
  }

  @Test func theAppTakesNineWaypoints() throws {
    let stops = try stops(12)
    let link = try #require(MapsHandoff.google(origin: origin(.hotel, stops), stops: stops, mode: .walk, surface: .app))
    #expect(query(link.url)["waypoints"]?.split(separator: "|").count == 9)
    #expect(query(link.url)["destination"] == pair(stops[9]))
    #expect(link.note == "Opens the next 10 stops")

    let exact = try #require(MapsHandoff.google(origin: origin(.hotel, stops), stops: Array(stops.prefix(10)), mode: .walk, surface: .app))
    #expect(exact.note == nil)
  }

  @Test func transitTakesOneLegToTheNextStop() throws {
    let stops = try stops(4)
    let link = try #require(MapsHandoff.google(origin: origin(.hotel, stops), stops: stops, mode: .transit, surface: .app))
    #expect(query(link.url)["waypoints"] == nil)
    #expect(query(link.url)["destination"] == pair(stops[0]))
    #expect(query(link.url)["travelmode"] == "transit")
    #expect(link.note == "Opens the next stop")

    let last = try #require(MapsHandoff.google(origin: origin(.hotel, stops), stops: [stops[3]], mode: .transit, surface: .app))
    #expect(last.note == nil)
  }

  @Test func nothingLeftIsNoLink() throws {
    let stops = try stops(2)
    #expect(MapsHandoff.google(origin: origin(.hotel, stops), stops: [], mode: .walk, surface: .app) == nil)
    #expect(MapsHandoff.apple(origin: origin(.hotel, stops), stops: [], mode: .walk) == nil)
  }

  @Test func appleMapsGetsTheNextLegInWalkCarAndTransit() throws {
    let stops = try stops(3)
    let walk = try #require(MapsHandoff.apple(origin: origin(.hotel, stops), stops: stops, mode: .walk))
    #expect(walk.origin == MapsHandoff.Place(name: "Hotel Baixa", latitude: 38.7, longitude: -9.15))
    #expect(walk.destination.name == "S0")
    #expect(walk.destination.latitude == stops[0].coordinate?.latitude)
    #expect(walk.directionsMode == MKLaunchOptionsDirectionsModeWalking)

    #expect(MapsHandoff.apple(origin: origin(.hotel, stops), stops: stops, mode: .car)?.directionsMode == MKLaunchOptionsDirectionsModeDriving)
    #expect(MapsHandoff.apple(origin: origin(.hotel, stops), stops: stops, mode: .transit)?.directionsMode == MKLaunchOptionsDirectionsModeTransit)
    #expect(MapsHandoff.apple(origin: origin(.hotel, stops), stops: stops, mode: .bike) == nil)

    // From "my location" Maps starts at the device.
    let here = try #require(MapsHandoff.apple(origin: origin(.myLocation, stops), stops: stops, mode: .walk))
    #expect(here.origin == nil)
  }
}
