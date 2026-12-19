import Foundation
import LociConnectProto
import SwiftProtobuf

/// The place hero's arithmetic, kept apart from the views so it can be tested
/// (web: lib/dashboard/place-hero.ts — both clients must agree). Days are read
/// in the place's time zone: the server sends each day as local midnight
/// there, and `daily[0]` is not always today.
nonisolated enum PlaceHeroMath {
  /// The place's zone, or the device's when the server sent none or one this
  /// device does not know.
  static func zone(_ identifier: String) -> TimeZone {
    identifier.isEmpty ? .current : TimeZone(identifier: identifier) ?? .current
  }

  /// Whether the zone is real: without one the local time is hidden.
  static func knowsZone(_ identifier: String) -> Bool {
    !identifier.isEmpty && TimeZone(identifier: identifier) != nil
  }

  /// "2026-12-17": the calendar date of an instant at the place.
  static func localDateKey(_ instant: Date, zone identifier: String) -> String {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone(identifier)
    let parts = calendar.dateComponents([.year, .month, .day], from: instant)
    return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
  }

  private static func key(_ day: Loci_Localcontext_ForecastDay, zone: String) -> String? {
    day.hasDate ? localDateKey(day.date.date, zone: zone) : nil
  }

  /// Today's row, or nil when the forecast does not hold today.
  static func todayIndex(_ days: [Loci_Localcontext_ForecastDay], now: Date, zone: String) -> Int? {
    let today = localDateKey(now, zone: zone)
    return days.firstIndex { key($0, zone: zone) == today }
  }

  /// Today and the days after it, in the order sent: a cached brief from
  /// yesterday drops yesterday.
  static func daysFromToday(_ days: [Loci_Localcontext_ForecastDay], now: Date, zone: String) -> [Loci_Localcontext_ForecastDay] {
    let today = localDateKey(now, zone: zone)
    return days.filter { key($0, zone: zone).map { $0 >= today } ?? false }
  }

  /// "Thu", in the place's zone.
  static func dayLabel(_ day: Loci_Localcontext_ForecastDay, zone: String, locale: Locale = .current) -> String {
    format(day.date.date, zone: zone, locale: locale, template: "EEE")
  }

  /// "Thursday 17": with ten days shown, the weekday alone can name two days.
  static func dayName(_ day: Loci_Localcontext_ForecastDay, zone: String, locale: Locale = .current) -> String {
    "\(format(day.date.date, zone: zone, locale: locale, template: "EEEE")) \(format(day.date.date, zone: zone, locale: locale, template: "d"))"
  }

  /// "16 Dec" at the place.
  static func dateLabel(_ now: Date, zone: String, locale: Locale = .current) -> String {
    format(now, zone: zone, locale: locale, template: "dMMM")
  }

  /// "16:40" at the place; empty when the zone is unknown, so the hero never
  /// shows the device's clock as the place's.
  static func localTime(_ now: Date, zone identifier: String, locale: Locale = .current) -> String {
    guard knowsZone(identifier) else { return "" }
    return format(now, zone: identifier, locale: locale, template: "jjmm")
  }

  private static func format(_ date: Date, zone identifier: String, locale: Locale, template: String) -> String {
    let formatter = DateFormatter()
    formatter.locale = locale
    formatter.timeZone = zone(identifier)
    formatter.setLocalizedDateFormatFromTemplate(template)
    return formatter.string(from: date)
  }

  // MARK: - Bars

  struct Scale: Equatable {
    let min: Double
    let max: Double
  }

  /// One scale for the whole week, widened to take the temperature now, so
  /// bars compare across days. A flat week still gets a one-degree span.
  static func scale(_ days: [Loci_Localcontext_ForecastDay], current: Double? = nil) -> Scale? {
    guard !days.isEmpty else { return nil }
    var low = days.map(\.lowC).min() ?? 0
    var high = days.map(\.highC).max() ?? 0
    if let current, current.isFinite {
      low = Swift.min(low, current)
      high = Swift.max(high, current)
    }
    guard low.isFinite, high.isFinite else { return nil }
    return high - low < 1 ? Scale(min: low - 0.5, max: high + 0.5) : Scale(min: low, max: high)
  }

  private static func percent(_ value: Double) -> Double { (Swift.min(100, Swift.max(0, value)) * 10).rounded() / 10 }

  /// Where a day's bar starts and how wide it is, both in percent of the track.
  static func bar(_ day: Loci_Localcontext_ForecastDay, on scale: Scale) -> (left: Double, width: Double) {
    let span = scale.max - scale.min
    let left = (day.lowC - scale.min) / span * 100
    let right = (day.highC - scale.min) / span * 100
    return (percent(left), percent(Swift.max(right - left, 2)))
  }

  /// A temperature's position on the track, in percent.
  static func position(_ celsius: Double, on scale: Scale) -> Double {
    percent((celsius - scale.min) / (scale.max - scale.min) * 100)
  }

  /// Rain worth a tick: 20% or more, as a whole percent.
  static func rainTick(_ precipProb: Double) -> Int? {
    precipProb >= 0.2 ? Int((Swift.min(1, precipProb) * 100).rounded()) : nil
  }

  /// The day to suggest planning: after today, the least rain in 10% bands,
  /// then the high nearest 22°C, then the earliest. Needs a real choice.
  static func bestDayIndex(_ days: [Loci_Localcontext_ForecastDay], now: Date, zone: String) -> Int? {
    let today = localDateKey(now, zone: zone)
    let candidates = days.indices.filter { i in key(days[i], zone: zone).map { $0 > today } ?? false }
    guard candidates.count >= 2 else { return nil }
    func band(_ p: Double) -> Int { Int((p * 10).rounded()) }
    return candidates.min { a, b in
      let (da, db) = (days[a], days[b])
      if band(da.precipProb) != band(db.precipProb) { return band(da.precipProb) < band(db.precipProb) }
      let (ca, cb) = (abs(da.highC - 22), abs(db.highC - 22))
      if ca != cb { return ca < cb }
      return a < b
    }
  }

  // MARK: - Title

  /// The code points the bundled title subset holds. Keep in step with the
  /// font's `pyftsubset --unicodes` (docs/ios/ARCHITECTURE.md) and web.
  private static let titleRanges: [ClosedRange<UInt32>] = [
    0x20...0x3A, 0x41...0x5A, 0xB7...0xB7, 0xC0...0xD6, 0xD8...0xDE, 0x2013...0x2013, 0x2019...0x2019,
  ]

  static func titleText(_ name: String) -> String { name.uppercased(with: Locale(identifier: "en")) }

  /// Whether every glyph of the upper-cased name is in the subset. Any miss
  /// (ŁÓDŹ) sets the whole title in Outfit: one title never mixes two faces.
  static func fitsTitleFont(_ name: String) -> Bool {
    guard !name.trimmingCharacters(in: .whitespaces).isEmpty else { return false }
    return titleText(name).unicodeScalars.allSatisfy { scalar in titleRanges.contains { $0.contains(scalar.value) } }
  }

  /// "38.72° N 9.14° W", as the web hero prints it.
  static func coordinates(latitude: Double, longitude: Double) -> String {
    let lat = String(format: "%.2f° %@", abs(latitude), latitude < 0 ? "S" : "N")
    let lon = String(format: "%.2f° %@", abs(longitude), longitude < 0 ? "W" : "E")
    return "\(lat) \(lon)"
  }

  // MARK: - Highlights

  /// "350 m N": distance and compass point from where the traveller stands.
  static func bearingLabel(fromLatitude lat1: Double, longitude lon1: Double, toLatitude lat2: Double, longitude lon2: Double) -> String {
    let rad = Double.pi / 180
    let (p1, p2) = (lat1 * rad, lat2 * rad)
    let dp = p2 - p1
    let dl = (lon2 - lon1) * rad
    let a = pow(sin(dp / 2), 2) + cos(p1) * cos(p2) * pow(sin(dl / 2), 2)
    let metres = 2 * 6_371_000 * asin(Swift.min(1, a.squareRoot()))
    let y = sin(dl) * cos(p2)
    let x = cos(p1) * sin(p2) - sin(p1) * cos(p2) * cos(dl)
    let degrees = (atan2(y, x) / rad + 360).truncatingRemainder(dividingBy: 360)
    let compass = ["N", "NE", "E", "SE", "S", "SW", "W", "NW"][Int((degrees / 45).rounded()) % 8]
    let distance =
      metres < 1000
      ? "\(Swift.max(10, Int((metres / 10).rounded()) * 10)) m"
      : String(format: "%.1f km", (metres / 100).rounded() / 10)
    return "\(distance) \(compass)"
  }

  /// Whether the hero's credit row says "Estimated weather". The flag describes
  /// the days: a stub forecast, or days the fallback forecast while WeatherKit
  /// is credited for the current conditions. Only WeatherKit sends `current`,
  /// so with a temperature on show the label would wrongly cover it; the days
  /// say "estimated" beside their own heading instead. Web: `heroSaysEstimated`.
  static func heroSaysEstimated(_ brief: Loci_Localcontext_PlaceBrief) -> Bool {
    brief.weatherIsEstimated && !brief.hasCurrent
  }

  /// "Photo: Jane Doe, CC BY-SA 4.0 (blurred)".
  static func photoCredit(author: String, licence: String, modified: Bool) -> String {
    "Photo: \(author), \(licence)\(modified ? " (blurred)" : "")"
  }

  /// A Wikimedia Commons original as a thumbnail. Commons renders only its
  /// standard widths (250, 330, 500, 960, 1280…): anything else is an error,
  /// not an image. Other hosts and SVGs pass through.
  static func commonsThumb(_ url: String, width: Int) -> String {
    let prefix = "https://upload.wikimedia.org/wikipedia/commons/"
    guard url.hasPrefix(prefix) else { return url }
    let path = url.dropFirst(prefix.count).prefix { $0 != "?" && $0 != "#" }
    let parts = path.split(separator: "/", omittingEmptySubsequences: false)
    guard parts.count == 3, parts[0].count == 1, parts[1].count == 2, parts[1].hasPrefix(parts[0]), !parts[2].isEmpty,
      !parts[2].lowercased().hasSuffix(".svg")
    else { return url }
    return "\(prefix)thumb/\(parts[0])/\(parts[1])/\(parts[2])/\(width)px-\(parts[2])"
  }
}
