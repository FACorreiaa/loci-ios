import CoreLocation
import Foundation
import LociConnectProto
import MapKit
import SwiftProtobuf
import Testing

@testable import loci

struct LiveDayFormatTests {
  private typealias Fixtures = LiveDayFixtures

  @Test func lettersThenNumbers() {
    #expect(LiveDayFormat.letter(0) == "A")
    #expect(LiveDayFormat.letter(25) == "Z")
    #expect(LiveDayFormat.letter(26) == "27")
    #expect(LiveDayFormat.letter(-1) == "0")
  }

  @Test func durationsRoundToMinutesAndMarkEstimates() {
    #expect(LiveDayFormat.duration(20) == "1 min")
    #expect(LiveDayFormat.duration(12 * 60) == "12 min")
    #expect(LiveDayFormat.duration(65 * 60) == "1 h 05")
    #expect(LiveDayFormat.duration(12 * 60, isEstimate: true) == "~12 min")
    #expect(LiveDayFormat.duration(nil) == nil)
  }

  @Test func aLegIsTimeThenDistanceOrDistanceAlone() {
    let locale = Locale(identifier: "pt_PT")
    let far = LiveDayFormat.distance(850, locale: locale)
    #expect(far.contains("850"))
    let real = RouteLeg(coordinates: [], meters: 850, seconds: 720)
    #expect(LiveDayFormat.leg(real, locale: locale) == "12 min · \(far)")
    // An estimated transit leg has no time to give.
    let transit = RouteLeg(coordinates: [], meters: 1200, seconds: nil, isEstimate: true)
    #expect(LiveDayFormat.leg(transit, locale: locale) == LiveDayFormat.distance(1200, locale: locale))
    #expect(LiveDayFormat.leg(nil) == nil)
  }

  // MARK: Where the trip screen opens

  private var utc: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
    return calendar
  }

  private func dated(_ day: Loci_Trip_TripDay, _ dayOfMonth: Int) -> Loci_Trip_TripDay {
    var day = day
    day.date = Google_Protobuf_Timestamp(date: utc.date(from: DateComponents(year: 2026, month: 12, day: dayOfMonth)) ?? Date())
    return day
  }

  private func noon(_ dayOfMonth: Int) -> Date {
    utc.date(from: DateComponents(year: 2026, month: 12, day: dayOfMonth, hour: 12)) ?? Date()
  }

  @Test func opensOnTodayWhenTheTripHasIt() {
    let trip = Fixtures.trip([
      dated(Fixtures.day("d1", [Fixtures.stop("a")]), 3),
      dated(Fixtures.day("d2", [Fixtures.stop("b")], number: 2), 4),
    ])
    #expect(LiveDayFormat.opening(for: trip, now: noon(4), calendar: utc) == .day(id: "d2"))
    // Not on the trip's dates: its first day with stops.
    #expect(LiveDayFormat.opening(for: trip, now: noon(20), calendar: utc) == .day(id: "d1"))
  }

  @Test func aTravelDayAndATripWithNoStopsOpenOnOverview() {
    var travel = dated(Fixtures.day("d1", [Fixtures.stop("a")]), 3)
    travel.travelDay = true
    let trip = Fixtures.trip([travel, dated(Fixtures.day("d2", [Fixtures.stop("b")], number: 2), 4)])
    #expect(LiveDayFormat.opening(for: trip, now: noon(3), calendar: utc) == .overview)
    // Undated, the travel day is passed over for the first day to walk.
    var undated = Fixtures.day("d1", [Fixtures.stop("a")])
    undated.travelDay = true
    #expect(LiveDayFormat.opening(for: Fixtures.trip([undated, Fixtures.day("d2", [Fixtures.stop("b")], number: 2)])) == .day(id: "d2"))

    #expect(LiveDayFormat.opening(for: Fixtures.trip([Fixtures.day("d1", [])])) == .overview)
    #expect(LiveDayFormat.opening(for: Fixtures.trip([])) == .overview)
    // Today has nothing planned yet.
    let empty = Fixtures.trip([dated(Fixtures.day("d1", []), 3), dated(Fixtures.day("d2", [Fixtures.stop("b")], number: 2), 4)])
    #expect(LiveDayFormat.opening(for: empty, now: noon(3), calendar: utc) == .overview)
  }

  // MARK: Analytics

  @Test func openedCarriesCountsAndKindsAndNoPlaces() throws {
    var trip = Fixtures.trip(stops: ["a", "b", "c"])
    trip.days[0].stops[0].status = .done
    let model = try #require(LiveDayModel(trip: trip, dayID: "d1"))
    let origin = OriginPolicy.resolve(explicit: nil, location: .denied, hotel: nil, stops: model.stops)
    let properties = LiveDayAnalytics.openedProperties(dayNumber: 1, canEdit: false, stops: model.stops, mode: .car, origin: origin)

    #expect(properties["access"] as? String == "read_only")
    #expect(properties["stops"] as? Int == 3)
    #expect(properties["open"] as? Int == 2)
    #expect(properties["mode"] as? String == "car")
    #expect(properties["start"] as? String == "stop")
    #expect(properties["day"] as? Int == 1)
    #expect(Set(properties.keys) == ["access", "stops", "open", "mode", "start", "day"])
    #expect(LiveDayAnalytics.kind(nil) == "default")
    #expect(LiveDayAnalytics.kind(.mapPoint(latitude: 1, longitude: 2)) == "map_point")
  }
}

struct LiveSheetDetentTests {
  @Test func heightsGrowAndStayInsideTheScreen() {
    let heights = LiveSheetDetent.allCases.map { $0.height(in: 700, low: 150) }
    #expect(heights == [150, 420, 644])
    // A short screen: nothing is taller than it.
    #expect(LiveSheetDetent.allCases.allSatisfy { $0.height(in: 200, low: 150) <= 200 })
  }

  @Test func aDragSettlesWhereItWasHeading() {
    // Let go just above the small height, still: back to small.
    #expect(LiveSheetDetent.settling(from: 200, predicted: 200, in: 700, low: 150) == .low)
    // The same place, flicked up: the middle.
    #expect(LiveSheetDetent.settling(from: 200, predicted: 560, in: 700, low: 150) == .mid)
    #expect(LiveSheetDetent.settling(from: 600, predicted: 640, in: 700, low: 150) == .high)
    #expect(LiveSheetDetent.settling(from: 430, predicted: 0, in: 700, low: 150) == .low)
  }

  @Test func largeTextGetsATallerMiddle() {
    #expect(LiveSheetDetent.mid.height(in: 700, low: 150, roomy: true) == 504)
    // The ends do not move, and the middle stays between them.
    #expect(LiveSheetDetent.low.height(in: 700, low: 150, roomy: true) == 150)
    #expect(LiveSheetDetent.high.height(in: 700, low: 150, roomy: true) == 644)
    // A drag let go at 470 is nearer the taller middle than the top.
    #expect(LiveSheetDetent.settling(from: 470, predicted: 470, in: 700, low: 150, roomy: true) == .mid)
  }
}

struct LiveMapWindowTests {
  /// The content, as the camera will show it, sits in the free part of the
  /// map: under `top`, above `bottom`, and not wider than the view.
  @Test func theRouteFitsBetweenTheSwitcherAndTheSheet() {
    let window = LiveMapWindow(size: CGSize(width: 400, height: 800), top: 100, bottom: 400)
    for content in [MKMapRect(x: 1000, y: 2000, width: 300, height: 900), MKMapRect(x: 1000, y: 2000, width: 900, height: 100)] {
      let rect = window.rect(showing: content)
      // MapKit fits the rect to the view: the same scale on both axes.
      #expect(abs(rect.size.width / rect.size.height - 0.5) < 0.0001)
      let perPoint = rect.size.height / 800
      let freeTop = rect.origin.y + 100 * perPoint
      let freeBottom = rect.origin.y + rect.size.height - 400 * perPoint
      #expect(content.origin.y >= freeTop - 0.001)
      #expect(content.origin.y + content.size.height <= freeBottom + 0.001)
      #expect(content.origin.x >= rect.origin.x - 0.001)
      #expect(content.origin.x + content.size.width <= rect.origin.x + rect.size.width + 0.001)
    }
  }

  @Test func aSheetThatLeavesNoRoomChangesNothing() {
    let content = MKMapRect(x: 0, y: 0, width: 10, height: 10)
    #expect(MKMapRectEqualToRect(LiveMapWindow(size: CGSize(width: 400, height: 800), top: 100, bottom: 660).rect(showing: content), content))
  }

  @Test func oneStopStillGetsAFewStreetsAroundIt() throws {
    let rect = try #require(LiveDayMap.frame(around: [LiveDayFixtures.baixa]))
    #expect(rect.size.width > 0)
    #expect(rect.size.width / MKMapPointsPerMeterAtLatitude(LiveDayFixtures.baixa.latitude) > 700)
    #expect(LiveDayMap.frame(around: []) == nil)
  }

  @Test func foldLineCountsDoneAndSkipped() throws {
    var trip = LiveDayFixtures.trip(stops: ["a", "b", "c", "d"])
    trip.days[0].stops[0].status = .done
    trip.days[0].stops[1].status = .done
    trip.days[0].stops[2].status = .skipped
    let stops = try #require(LiveDayModel(trip: trip, dayID: "d1")).stops.filter { $0.status != .open }
    #expect(LiveFoldLine.text(stops) == "2 done, 1 skipped")
    #expect(LiveFoldLine.text(Array(stops.prefix(1))) == "1 done")
    #expect(LiveFoldLine.text(Array(stops.suffix(1))) == "1 skipped")
  }

  @Test func pinsCarryTheLetterOfTheirRowAndOnlyTheNextIsStrong() throws {
    var trip = LiveDayFixtures.trip(stops: ["a", "b", "c"])
    trip.days[0].stops[0].status = .done
    var nowhere = LiveDayFixtures.stop("nowhere", north: nil)
    nowhere.orderIndex = 3
    trip.days[0].stops.append(nowhere)
    let stops = try #require(LiveDayModel(trip: trip, dayID: "d1")).stops
    let pins = LiveDayPin.pins(stops: stops, nextID: "b")
    #expect(pins.map(\.letter) == ["A", "B", "C"])
    #expect(pins.map(\.role) == [.done, .next, .upcoming])
    #expect(LiveDayPin.role(of: stops[3], nextID: "b") == .offRoute)
  }
}
