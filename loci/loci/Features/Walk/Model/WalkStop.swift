import CoreLocation
import Foundation
import LociConnectProto

/// One place on a day being walked: a name, where it is, and the POI the
/// directions are fetched for. Only stops with a usable coordinate become one.
nonisolated struct WalkStop: Identifiable, Hashable {
  let id: String
  let name: String
  let poi: Loci_Poi_POIDetailedInfo
  let coordinate: CLLocationCoordinate2D

  static func == (a: WalkStop, b: WalkStop) -> Bool { a.id == b.id }
  func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

/// A day of stops to walk in order, from a trip day or a saved itinerary's day.
/// `withoutLocation` counts the stops left out because they have no coordinate.
nonisolated struct WalkDay: Identifiable, Hashable {
  let id: String
  let title: String
  let stops: [WalkStop]
  let withoutLocation: Int
  /// The version of the trip the day was built from; 0 for a day from an itinerary search.
  var tripVersion: Int64 = 0

  /// The saved trip this day belongs to, for days built from a trip
  /// (`trip:<tripId>:<dayId>`, or `trip:<tripId>:left:<cityKey>` for the
  /// leftovers walk); nil for a day from an itinerary search.
  var tripID: String? {
    let parts = id.split(separator: ":", maxSplits: 3, omittingEmptySubsequences: false)
    guard parts[0] == "trip", parts.count == 3 || (parts.count == 4 && parts[2] == "left"), !parts[1].isEmpty else { return nil }
    return String(parts[1])
  }

  /// The trip day, for days built from a trip; nil otherwise, and nil for
  /// the leftovers walk, which spans days.
  var tripDayID: String? {
    let parts = id.split(separator: ":", omittingEmptySubsequences: false)
    guard parts.count == 3, parts[0] == "trip", !parts[1].isEmpty, !parts[2].isEmpty else { return nil }
    return String(parts[2])
  }

  /// The city key of a leftovers walk (`trip:<id>:left:<key>`); `""` is a real
  /// key. Nil for every other day.
  var leftCityKey: String? {
    let parts = id.split(separator: ":", maxSplits: 3, omittingEmptySubsequences: false)
    guard parts.count == 4, parts[0] == "trip", parts[2] == "left" else { return nil }
    return String(parts[3])
  }

  /// The line about stops left out for want of a position.
  static func skippingNote(_ count: Int) -> String {
    String(AttributedString(localized: "Skipping ^[\(count) stop](inflect: true) with no location").characters)
  }

  static func from(trip: Loci_Trip_TripDraft, day: Loci_Trip_TripDay) -> WalkDay {
    let stops = day.stops.compactMap { walkStop($0, in: day, of: trip) }
    let city = day.cityName.isEmpty || day.cityName == trip.cityName ? "" : " · \(day.cityName)"
    return WalkDay(
      id: "trip:\(trip.id):\(day.id)",
      title: "Day \(day.dayNumber)\(city)",
      stops: stops,
      withoutLocation: day.stops.count - stops.count,
      tripVersion: trip.version
    )
  }

  private static func walkStop(_ stop: Loci_Trip_TripStop, in day: Loci_Trip_TripDay, of trip: Loci_Trip_TripDraft) -> WalkStop? {
    let cityName = day.cityName.isEmpty ? trip.cityName : day.cityName
    guard let place = DayTimeline.place(of: stop, cityName: cityName) else { return nil }
    let coordinate = CLLocationCoordinate2D(latitude: place.latitude, longitude: place.longitude)
    return WalkStop(id: stop.id, name: stop.name.isEmpty ? place.name : stop.name, poi: place, coordinate: coordinate)
  }

  /// One city's leftovers as a day: `order` mapped through each stop's own day
  /// and city. Ids the trip no longer has are skipped, and stops with no
  /// coordinate are counted in `withoutLocation`.
  static func leftovers(trip: Loci_Trip_TripDraft, city: String, order: [String]) -> WalkDay {
    var stops: [WalkStop] = []
    var without = 0
    for id in order {
      guard let day = trip.days.first(where: { $0.stops.contains { $0.id == id } }),
        let stop = day.stops.first(where: { $0.id == id })
      else { continue }
      if let walkStop = walkStop(stop, in: day, of: trip) { stops.append(walkStop) } else { without += 1 }
    }
    let name = trip.days.lazy.compactMap { day -> String? in
      let named = day.cityName.isEmpty ? trip.cityName : day.cityName
      return Leftovers.key(named) == city ? (named.isEmpty ? trip.title : named) : nil
    }.first ?? trip.title
    return WalkDay(
      id: "trip:\(trip.id):\(Leftovers.dayID(city))",
      title: TripProgressCopy.leftToSee(name),
      stops: stops,
      withoutLocation: without,
      tripVersion: trip.version
    )
  }

  /// The walkable days of a restored itinerary search.
  static func days(from state: SearchState) -> [WalkDay] {
    state.dayGroups
      .map { from(group: $0, sessionId: state.sessionId ?? "", cityName: state.cityName ?? "") }
      .filter { !$0.stops.isEmpty }
  }

  static func from(group: DayGroup, sessionId: String, cityName: String) -> WalkDay {
    let usable = group.stops.filter(GoogleMapsRoute.hasCoordinate)
    let stops = usable.map { place in
      var poi = place
      if poi.city.isEmpty { poi.city = cityName }
      let coordinate = CLLocationCoordinate2D(latitude: place.latitude, longitude: place.longitude)
      return WalkStop(id: place.stableID, name: place.name, poi: poi, coordinate: coordinate)
    }
    return WalkDay(
      id: "session:\(sessionId):\(group.number)",
      title: cityName.isEmpty ? "Day \(group.number)" : "Day \(group.number) · \(cityName)",
      stops: stops,
      withoutLocation: group.stops.count - stops.count
    )
  }
}
