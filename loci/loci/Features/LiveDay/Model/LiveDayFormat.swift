import Foundation
import LociConnectProto

/// How the live day writes its times, distances and stop letters.
nonisolated enum LiveDayFormat {
  /// A, B, C … Z for the first twenty-six stops of a day, numbers after.
  static func letter(_ index: Int) -> String {
    guard (0..<26).contains(index) else { return "\(index + 1)" }
    return String(Character(UnicodeScalar(UInt8(65 + index))))
  }

  /// "12 min", "1 h 05", and "~12 min" for an estimate. Nil when nothing can
  /// say (a transit leg with no answer). Never under a minute.
  static func duration(_ seconds: TimeInterval?, isEstimate: Bool = false) -> String? {
    guard let seconds, seconds.isFinite, seconds >= 0 else { return nil }
    let minutes = max(1, Int((seconds / 60).rounded()))
    let text =
      minutes < 60
      ? String(localized: "\(minutes) min")
      : String(localized: "\(minutes / 60) h \(String(format: "%02d", minutes % 60))")
    return isEstimate ? "~\(text)" : text
  }

  /// The same time for VoiceOver: "1 hour, 5 minutes".
  static func spokenDuration(_ seconds: TimeInterval?, isEstimate: Bool = false, locale: Locale = .current) -> String? {
    guard let seconds, seconds.isFinite, seconds >= 0 else { return nil }
    let minutes = max(1, Int((seconds / 60).rounded()))
    let text = Duration.seconds(minutes * 60).formatted(.units(allowed: [.hours, .minutes], width: .wide).locale(locale))
    return isEstimate ? String(localized: "about \(text)") : text
  }

  /// "850 m", "1.2 km", or miles where the phone uses them.
  static func distance(_ meters: Double, locale: Locale = .current) -> String {
    Measurement(value: max(meters, 0), unit: UnitLength.meters)
      .formatted(.measurement(width: .abbreviated, usage: .road, numberFormatStyle: .number.precision(.fractionLength(0...1))).locale(locale))
  }

  /// A leg as a row writes it: "12 min · 850 m". Nil while it is on its way.
  static func leg(_ leg: RouteLeg?, locale: Locale = .current) -> String? {
    guard let leg else { return nil }
    let far = distance(leg.meters, locale: locale)
    guard let time = duration(leg.seconds, isEstimate: leg.isEstimate) else { return far }
    return "\(time) · \(far)"
  }

  /// Where the day screen opens for a trip.
  enum Opening: Equatable, Sendable {
    case day(id: String)
    /// Nothing to walk: a trip with no stops, or a travel day.
    case overview
  }

  /// Today when the trip has a day dated today, else its first day with
  /// stops. Today being a travel day, or empty, opens Overview: so does a
  /// trip with no stops at all.
  static func opening(for trip: Loci_Trip_TripDraft, now: Date = Date(), calendar: Calendar = .current) -> Opening {
    if let today = today(in: trip, now: now, calendar: calendar) {
      return today.travelDay || today.stops.isEmpty ? .overview : .day(id: today.id)
    }
    guard let first = trip.days.first(where: { !$0.travelDay && !$0.stops.isEmpty }) else { return .overview }
    return .day(id: first.id)
  }

  /// The trip's day dated today, if it has one: the trip is live.
  static func today(in trip: Loci_Trip_TripDraft, now: Date = Date(), calendar: Calendar = .current) -> Loci_Trip_TripDay? {
    trip.days.first { day in
      guard let midnight = DayTimeline.localMidnight(of: day, calendar: calendar) else { return false }
      return calendar.isDate(midnight, inSameDayAs: now)
    }
  }
}
