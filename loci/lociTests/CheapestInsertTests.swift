import CoreLocation
import Foundation
import LociConnectProto
import Testing

@testable import loci

/// Where a new place goes on a day (web: lib/liveday/cheapest-insert.test.ts).
struct CheapestInsertTests {
  private typealias Fixtures = LiveDayFixtures

  private func place(north: Double?) -> Loci_Poi_POIDetailedInfo {
    var place = Loci_Poi_POIDetailedInfo()
    place.name = "Place"
    if let north {
      place.latitude = Fixtures.baixa.latitude + north / 100
      place.longitude = Fixtures.baixa.longitude
    }
    return place
  }

  private func day(_ stops: Loci_Trip_TripStop...) -> Loci_Trip_TripDay { Fixtures.day("d1", stops) }

  @Test func goesBetweenTheStopsItLiesBetween() throws {
    let at = try #require(
      CheapestInsert.find(place(north: 1.5), in: day(Fixtures.stop("a", north: 0), Fixtures.stop("b", north: 1), Fixtures.stop("c", north: 2)))
    )
    #expect(at.afterStopID == "b")
    #expect(at.afterName == "B")
    // On the way: nothing to add, and never less than nothing.
    #expect(at.seconds >= 0)
    #expect(at.seconds < 1)
    #expect(at.extra == "~1 min")
  }

  @Test func goesLastWhenItLiesPastTheEnd() throws {
    let at = try #require(CheapestInsert.find(place(north: 2), in: day(Fixtures.stop("a", north: 0), Fixtures.stop("b", north: 1))))
    #expect(at.afterStopID == "b")
    // 1.1 km in a straight line, times 1.3, at 1.3 m/s.
    #expect(abs(at.seconds - 1112) < 5)
  }

  /// Going first would take a second call: it goes after the first stop instead.
  @Test func neverGoesFirst() {
    let at = CheapestInsert.find(place(north: -1), in: day(Fixtures.stop("a", north: 0), Fixtures.stop("b", north: 5)))
    #expect(at?.afterStopID == "a")
  }

  @Test func onlyStopsStillToDoWithAPositionCount() {
    let stops = day(
      Fixtures.stop("done", north: 1.4, status: .done),
      Fixtures.stop("skipped", north: 1.5, status: .skipped),
      Fixtures.stop("nowhere", north: nil),
      Fixtures.stop("open", north: 4)
    )
    #expect(CheapestInsert.find(place(north: 1.5), in: stops)?.afterStopID == "open")
  }

  @Test func readsTheDaysOrderNotTheLists() {
    var mixed = day(Fixtures.stop("a", north: 0), Fixtures.stop("b", north: 1), Fixtures.stop("c", north: 2))
    mixed.stops.reverse()
    #expect(CheapestInsert.find(place(north: 1.5), in: mixed)?.afterStopID == "b")
  }

  @Test func nothingToMeasureFromIsNoAnswer() {
    #expect(CheapestInsert.find(place(north: nil), in: day(Fixtures.stop("a"))) == nil)
    #expect(CheapestInsert.find(place(north: 1), in: day()) == nil)
    #expect(CheapestInsert.find(place(north: 1), in: day(Fixtures.stop("a", north: nil))) == nil)
  }

  @Test func anotherCityIsFar() throws {
    let at = try #require(CheapestInsert.find(place(north: 240), in: day(Fixtures.stop("a", north: 0))))
    #expect(at.isFar)
  }
}
