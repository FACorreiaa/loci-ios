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

  /// The saved trip this day belongs to, for days built from a trip
  /// (`trip:<tripId>:<dayId>`); nil for a day from an itinerary search.
  var tripID: String? {
    let parts = id.split(separator: ":", omittingEmptySubsequences: false)
    guard parts.count == 3, parts[0] == "trip", !parts[1].isEmpty else { return nil }
    return String(parts[1])
  }

  /// The trip day, for days built from a trip; nil otherwise.
  var tripDayID: String? {
    let parts = id.split(separator: ":", omittingEmptySubsequences: false)
    guard parts.count == 3, parts[0] == "trip", !parts[1].isEmpty, !parts[2].isEmpty else { return nil }
    return String(parts[2])
  }

  static func from(trip: Loci_Trip_TripDraft, day: Loci_Trip_TripDay) -> WalkDay {
    let cityName = day.cityName.isEmpty ? trip.cityName : day.cityName
    var stops: [WalkStop] = []
    for stop in day.stops {
      guard let place = DayTimeline.place(of: stop, cityName: cityName) else { continue }
      let coordinate = CLLocationCoordinate2D(latitude: place.latitude, longitude: place.longitude)
      stops.append(WalkStop(id: stop.id, name: stop.name.isEmpty ? place.name : stop.name, poi: place, coordinate: coordinate))
    }
    let city = day.cityName.isEmpty || day.cityName == trip.cityName ? "" : " · \(day.cityName)"
    return WalkDay(
      id: "trip:\(trip.id):\(day.id)",
      title: "Day \(day.dayNumber)\(city)",
      stops: stops,
      withoutLocation: day.stops.count - stops.count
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
