import Foundation
import LociConnectProto
import SwiftProtobuf
import Testing
import UIKit

@testable import loci

/// The same vectors as web's place-hero.test.ts, so both clients agree.
struct PlaceHeroMathTests {
  private static let tokyo = "Asia/Tokyo"
  /// 16 Dec 2026, 23:30 UTC: already the 17th in Tokyo.
  private static let now = Date(timeIntervalSince1970: 1_797_463_800)

  /// Local midnight at the place, as the server sends it.
  private static func day(_ iso: String, _ high: Double, _ low: Double, rain: Double = 0) -> Loci_Localcontext_ForecastDay {
    var day = Loci_Localcontext_ForecastDay()
    day.date = Google_Protobuf_Timestamp(date: ISO8601DateFormatter().date(from: iso) ?? .distantPast)
    day.highC = high
    day.lowC = low
    day.condition = "Clear"
    day.precipProb = rain
    return day
  }

  private static let week = [
    day("2026-12-16T15:00:00Z", 10, 3),
    day("2026-12-17T15:00:00Z", 12, 4, rain: 0.6),
    day("2026-12-18T15:00:00Z", 14, 6, rain: 0.1),
    day("2026-12-19T15:00:00Z", 22, 9, rain: 0.12),
  ]

  @Test func todayIsThePlacesCalendarDay() {
    #expect(PlaceHeroMath.localDateKey(Self.now, zone: Self.tokyo) == "2026-12-17")
    #expect(PlaceHeroMath.todayIndex(Self.week, now: Self.now, zone: Self.tokyo) == 0)
    #expect(PlaceHeroMath.todayIndex(Array(Self.week.dropFirst()), now: Self.now, zone: Self.tokyo) == nil)
    let en = Locale(identifier: "en_GB")
    #expect(PlaceHeroMath.dayLabel(Self.week[0], zone: Self.tokyo, locale: en) == "Thu")
    #expect(PlaceHeroMath.dayName(Self.week[0], zone: Self.tokyo, locale: en) == "Thursday 17")
  }

  @Test func hidesTheLocalTimeWithoutAZone() {
    let en = Locale(identifier: "en_GB")
    #expect(PlaceHeroMath.localTime(Self.now, zone: "", locale: en).isEmpty)
    #expect(PlaceHeroMath.localTime(Self.now, zone: "Not/AZone", locale: en).isEmpty)
    #expect(PlaceHeroMath.localTime(Self.now, zone: Self.tokyo, locale: en) == "08:30")
  }

  @Test func dropsDaysBeforeToday() {
    let yesterday = Self.day("2026-12-15T15:00:00Z", 9, 2)
    #expect(PlaceHeroMath.daysFromToday([yesterday] + Self.week, now: Self.now, zone: Self.tokyo).count == 4)
  }

  @Test func everyDayOnOneScale() throws {
    let scale = try #require(PlaceHeroMath.scale(Self.week))
    #expect(scale == .init(min: 3, max: 22))
    let first = PlaceHeroMath.bar(Self.week[0], on: scale)
    #expect(first.left == 0 && first.width == 36.8)
    let last = PlaceHeroMath.bar(Self.week[3], on: scale)
    #expect(last.left == 31.6 && last.width == 68.4)
    let widened = try #require(PlaceHeroMath.scale(Self.week, current: 1))
    #expect(widened == .init(min: 1, max: 22))
    #expect(PlaceHeroMath.position(1, on: widened) == 0)
  }

  @Test func aFlatWeekStillDraws() throws {
    let flat = [Self.day("2026-12-16T15:00:00Z", 10, 10)]
    let scale = try #require(PlaceHeroMath.scale(flat))
    #expect(scale.max - scale.min == 1)
    #expect(PlaceHeroMath.bar(flat[0], on: scale).width > 0)
    #expect(PlaceHeroMath.scale([]) == nil)
  }

  @Test func rainTickFromTwentyPercent() {
    #expect(PlaceHeroMath.rainTick(0.19) == nil)
    #expect(PlaceHeroMath.rainTick(0.2) == 20)
    #expect(PlaceHeroMath.rainTick(1.4) == 100)
  }

  @Test func bestDayIsDriestThenNearestTwentyTwo() {
    // The 18th and 19th share the 10% band; the 19th's 22°C wins.
    #expect(PlaceHeroMath.bestDayIndex(Self.week, now: Self.now, zone: Self.tokyo) == 3)
    #expect(PlaceHeroMath.bestDayIndex(Array(Self.week.prefix(2)), now: Self.now, zone: Self.tokyo) == nil)
    #expect(PlaceHeroMath.bestDayIndex([], now: Self.now, zone: Self.tokyo) == nil)
    let tie = [Self.day("2026-12-17T15:00:00Z", 20, 9), Self.day("2026-12-18T15:00:00Z", 20, 9)]
    #expect(PlaceHeroMath.bestDayIndex(tie, now: Self.now, zone: Self.tokyo) == 0)
  }

  @Test(arguments: [
    ("Rome", true), ("São Paulo", true), ("San Sebastián de los Reyes", true), ("Zürich", true), ("Hà Nội", false),
    ("Łódź", false), ("東京", false), ("   ", false),
  ])
  func titleFontFits(name: String, fits: Bool) {
    #expect(PlaceHeroMath.fitsTitleFont(name) == fits)
  }

  @Test func titleFontIsBundled() {
    #expect(UIFont(name: "SofiaSansExtraCondensed-ExtraBold", size: 40) != nil)
  }

  @Test func bearingSaysDistanceAndCompassPoint() {
    #expect(PlaceHeroMath.bearingLabel(fromLatitude: 38.71, longitude: -9.14, toLatitude: 38.7131, longitude: -9.1405) == "350 m N")
    #expect(PlaceHeroMath.bearingLabel(fromLatitude: 38.71, longitude: -9.14, toLatitude: 38.7, longitude: -9.15) == "1.4 km SW")
  }

  @Test func creditsAndCoordinates() {
    #expect(PlaceHeroMath.photoCredit(author: "Jane Doe", licence: "CC BY-SA 4.0", modified: true) == "Photo: Jane Doe, CC BY-SA 4.0 (blurred)")
    #expect(PlaceHeroMath.coordinates(latitude: 38.7223, longitude: -9.1393) == "38.72° N 9.14° W")
  }

  @Test func heroSaysEstimatedOnlyWithoutACurrentTemperature() {
    var stub = Loci_Localcontext_PlaceBrief()
    stub.weatherIsEstimated = true
    #expect(PlaceHeroMath.heroSaysEstimated(stub))

    var borrowed = stub
    borrowed.current.tempC = 14
    #expect(!PlaceHeroMath.heroSaysEstimated(borrowed))

    #expect(!PlaceHeroMath.heroSaysEstimated(Loci_Localcontext_PlaceBrief()))
  }

  @Test func commonsThumbnails() {
    let original = "https://upload.wikimedia.org/wikipedia/commons/b/b6/Alfama-CCBY.jpg?utm_source=x"
    #expect(PlaceHeroMath.commonsThumb(original, width: 500) == "https://upload.wikimedia.org/wikipedia/commons/thumb/b/b6/Alfama-CCBY.jpg/500px-Alfama-CCBY.jpg")
    #expect(PlaceHeroMath.commonsThumb("https://media.example/x.jpg", width: 500) == "https://media.example/x.jpg")
    let svg = "https://upload.wikimedia.org/wikipedia/commons/a/ab/Map.svg"
    #expect(PlaceHeroMath.commonsThumb(svg, width: 500) == svg)
  }

  @Test func dominantColourOnlyAsHex() {
    #expect(PlaceHeroColor.hex("#908277") == 0x908277)
    #expect(PlaceHeroColor.hex("908277") == nil)
    #expect(PlaceHeroColor.hex("rgb(1,2,3)") == nil)
  }
}
