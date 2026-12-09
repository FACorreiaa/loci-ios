import CoreLocation
import Foundation

/// A point the route passes: the start, or a stop.
nonisolated struct RoutePoint: Hashable, Sendable {
  let latitude: Double
  let longitude: Double

  init(_ coordinate: CLLocationCoordinate2D) {
    latitude = coordinate.latitude
    longitude = coordinate.longitude
  }

  var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }
}

/// One leg the route needs, before anyone has asked for directions.
nonisolated struct PlannedLeg: Equatable, Sendable, Identifiable {
  let from: RoutePoint
  let to: RoutePoint
  /// Nil when the leg leaves a start that is not one of the day's stops.
  let fromStopID: String?
  let toStopID: String
  /// The leg ends at a stop whose position nobody could vouch for: drawn
  /// dashed and labelled "Couldn't check position".
  let isDoubtful: Bool

  var id: String { toStopID }

  func key(_ mode: TravelMode) -> LegKey { LegKey(from: from.coordinate, to: to.coordinate, mode: mode) }
}

/// The day's route as a list of legs (web: lib/liveday). Pure.
///
/// The route runs from the start through every open stop that has a position,
/// in the day's order. Done and skipped stops and stops without a position
/// are passed over, so the route joins their neighbours. When the start is
/// one of the day's stops, the route begins there and does not visit it twice.
nonisolated enum LiveRoute {
  /// Said on a leg to a stop whose position is doubtful.
  static let doubtfulLabel = String(localized: "Couldn't check position")

  /// The stops still to reach, in order: the route's stops, less the one it
  /// starts at.
  static func destinations(origin: ResolvedOrigin?, stops: [LiveStop]) -> [LiveStop] {
    stops.filter { $0.isOnRoute && $0.id != origin?.stopID }
  }

  static func legs(origin: ResolvedOrigin?, stops: [LiveStop]) -> [PlannedLeg] {
    guard let origin else { return [] }
    var from = RoutePoint(origin.coordinate)
    var fromStopID = origin.stopID
    var legs: [PlannedLeg] = []
    for stop in destinations(origin: origin, stops: stops) {
      guard let coordinate = stop.coordinate else { continue }
      let to = RoutePoint(coordinate)
      legs.append(PlannedLeg(from: from, to: to, fromStopID: fromStopID, toStopID: stop.id, isDoubtful: stop.isDoubtful))
      from = to
      fromStopID = stop.id
    }
    return legs
  }
}
