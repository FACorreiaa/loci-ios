import CoreLocation
import Foundation
import LociConnectProto

/// Where a new place costs a day the least (web: lib/liveday/cheapest-insert.ts).
///
/// The place goes after the stop where the detour is smallest, measured in
/// straight lines like the day's own estimates. Only the stops still to do
/// count, as on the route. A place can go after any stop, the last one
/// included, which AddStop says in one call (`after_stop_id`). It never goes
/// first: that would take a second call.
nonisolated struct CheapestInsert: Equatable, Sendable {
  /// A stop the place could follow.
  struct Stop: Sendable {
    let id: String
    let name: String
    let coordinate: CLLocationCoordinate2D
  }

  /// Further than this, the place belongs to another day or another city, and
  /// a walking time says nothing useful.
  static let farSeconds: TimeInterval = 2 * 60 * 60

  /// The stop the place goes right after.
  let afterStopID: String
  let afterName: String
  /// What it adds to the day's walk; never below zero.
  let seconds: TimeInterval

  var isFar: Bool { seconds > Self.farSeconds }

  /// "~6 min".
  var extra: String { LiveDayFormat.duration(seconds, isEstimate: true) ?? "" }

  /// Nil when the route has no stop to follow. `route` is the stops still to
  /// do that have a position, in the day's order.
  static func find(_ place: CLLocationCoordinate2D, route: [Stop]) -> Self? {
    var best: Self?
    for (index, stop) in route.enumerated() {
      var seconds = walk(stop.coordinate, place)
      if route.indices.contains(index + 1) {
        let next = route[index + 1].coordinate
        seconds += walk(place, next) - walk(stop.coordinate, next)
      }
      if best.map({ seconds < $0.seconds }) ?? true {
        best = Self(afterStopID: stop.id, afterName: stop.name, seconds: seconds)
      }
    }
    return best.map { Self(afterStopID: $0.afterStopID, afterName: $0.afterName, seconds: max(0, $0.seconds)) }
  }

  /// The same for a day as the server sent it. Nil when the place has no
  /// position, or no stop still to do has one.
  static func find(_ place: Loci_Poi_POIDetailedInfo, in day: Loci_Trip_TripDay) -> Self? {
    guard GoogleMapsRoute.hasCoordinate(place) else { return nil }
    let route = TripOrder.stops(of: day).compactMap { stop -> Stop? in
      guard LiveStopStatus(stop.status) == .open, let coordinate = DayTimeline.coordinate(of: stop) else { return nil }
      return Stop(id: stop.id, name: stop.name.isEmpty ? stop.poi.name : stop.name, coordinate: coordinate)
    }
    return find(CLLocationCoordinate2D(latitude: place.latitude, longitude: place.longitude), route: route)
  }

  private static func walk(_ from: CLLocationCoordinate2D, _ to: CLLocationCoordinate2D) -> TimeInterval {
    RouteEstimate.leg(from: from, to: to, mode: .walk).seconds ?? 0
  }
}
