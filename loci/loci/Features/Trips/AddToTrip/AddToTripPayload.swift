import Foundation
import LociConnectProto
import SwiftProtobuf

/// The requests Add to trip sends and the words it shows, kept pure so each
/// can be tested (web: lib/api/trips.ts useTrips / useAddStop / useSaveTrip).
nonisolated enum AddToTripPayload {
  /// web: useTrips → ListTrips{page 1, pageSize 50}, the same page TripsView asks for.
  /// The server rejects a ListTrips with no pagination, so Calendar sends this too.
  static func listTrips() -> Loci_Trip_ListTripsRequest {
    var request = Loci_Trip_ListTripsRequest()
    request.pagination.page = 1
    request.pagination.pageSize = 50
    return request
  }

  static func getTrip(id: String) -> Loci_Trip_GetTripRequest {
    var request = Loci_Trip_GetTripRequest()
    request.tripID = id
    return request
  }

  /// AddStop against a trip just read from GetTrip, so `baseVersion` is the
  /// server's current one. Web sends the version from its cached list, which
  /// no stop mutation refreshes: its second add in a row is refused.
  ///
  /// The day is named by its number and resolved to an id here, in the fresh
  /// trip: every save rewrites `trip_days`, so a day's id changes with each
  /// edit and an id picked from an older copy would no longer be found. Nil
  /// when the trip has no such day any more.
  ///
  /// The place goes after the stop where it costs the day's walk least, or at
  /// the end when that cannot be told. That too is worked out on the fresh
  /// trip: the older copy may name a stop since removed.
  static func addStop(
    to trip: Loci_Trip_TripDraft,
    dayNumber: Int32,
    poi: Loci_Poi_POIDetailedInfo,
    stopID: String = UUID().uuidString.lowercased()
  ) -> Loci_Trip_AddStopRequest? {
    guard let day = trip.days.first(where: { $0.dayNumber == dayNumber }), !day.id.isEmpty else { return nil }
    var request = Loci_Trip_AddStopRequest()
    request.tripID = trip.id
    request.dayID = day.id
    request.baseVersion = trip.version
    request.stop = TripEdits.stop(from: poi, orderIndex: day.stops.count, id: stopID)
    if let at = CheapestInsert.find(poi, in: day) { request.afterStopID = at.afterStopID }
    return request
  }

  /// "Create a trip" with nothing to pick from: SaveTrip{baseVersion 0} with
  /// the place's city and one day that already holds the place (Compare's
  /// path). `user_id` must be non-empty to pass validation; the handler takes
  /// the caller from the token, which is why web sends `"self"`.
  static func newTrip(for poi: Loci_Poi_POIDetailedInfo, cityName: String, userID: String?) -> Loci_Trip_SaveTripRequest {
    let city = cityName.trimmingCharacters(in: .whitespacesAndNewlines)
    var trip = Loci_Trip_TripDraft()
    trip.userID = (userID?.isEmpty == false ? userID : nil) ?? "self"
    trip.cityName = city
    if SavedPlace.isStoredID(poi.cityID) { trip.cityID = poi.cityID }
    trip.title = city.isEmpty ? "My trip" : "\(city) trip"
    trip.constraints.pace = .moderate
    var day = Loci_Trip_TripDay()
    day.dayNumber = 1
    day.cityName = city
    day.stops = [TripStopBuilder.stop(from: poi, orderIndex: 0)]
    trip.days = [day]
    var request = Loci_Trip_SaveTripRequest()
    request.trip = trip
    request.baseVersion = 0
    return request
  }

  /// The day offered first: the trip's first, or on a trip across cities the
  /// one the place costs least, so a Lisbon place is not offered a Porto day.
  static func defaultDay(of trip: Loci_Trip_TripDraft, for poi: Loci_Poi_POIDetailedInfo) -> Int32? {
    guard trip.cities.count > 1 else { return trip.days.first?.dayNumber }
    let costs = trip.days.compactMap { day in CheapestInsert.find(poi, in: day).map { (day: day.dayNumber, seconds: $0.seconds) } }
    return costs.min { $0.seconds < $1.seconds }?.day ?? trip.days.first?.dayNumber
  }

  // MARK: - Words

  /// "3 stops · adds ~6 min walk", from the copy in hand: the add works it out again.
  static func dayDetail(_ day: Loci_Trip_TripDay, for poi: Loci_Poi_POIDetailedInfo) -> String {
    guard let at = CheapestInsert.find(poi, in: day) else { return stopCount(day) }
    let cost = at.isFar ? String(localized: "far from this place") : String(localized: "adds \(at.extra) walk")
    return "\(stopCount(day)) · \(cost)"
  }

  static func tripTitle(_ trip: Loci_Trip_TripDraft) -> String {
    if !trip.title.isEmpty { return trip.title }
    return trip.cityName.isEmpty ? "Untitled trip" : trip.cityName
  }

  /// "Day 2 · Tue 3 Oct · Porto": the date when the day has one (stored as
  /// UTC midnight, so read in UTC), the city when it isn't the trip's own.
  static func dayLabel(_ day: Loci_Trip_TripDay, tripCity: String = "", locale: Locale = .current) -> String {
    var parts = ["Day \(day.dayNumber)"]
    if day.hasDate { parts.append(dayDate(day.date.date, locale: locale)) }
    if !day.cityName.isEmpty, day.cityName.caseInsensitiveCompare(tripCity) != .orderedSame { parts.append(day.cityName) }
    return parts.joined(separator: " · ")
  }

  static func stopCount(_ day: Loci_Trip_TripDay) -> String {
    String(AttributedString(localized: "^[\(day.stops.count) stop](inflect: true)").characters)
  }

  static func addedMessage(dayNumber: Int32, after name: String = "") -> String {
    name.isEmpty ? "Added to Day \(dayNumber)" : "Added to Day \(dayNumber), after \(name)"
  }

  private static func dayDate(_ date: Date, locale: Locale) -> String {
    var style = Date.FormatStyle(date: .omitted, time: .omitted).weekday(.abbreviated).day().month(.abbreviated)
    style.timeZone = TimeZone(identifier: "UTC") ?? .gmt
    style.locale = locale
    return date.formatted(style)
  }
}
