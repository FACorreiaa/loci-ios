import CoreLocation
import Foundation

/// How the day is travelled. Walk, bike and car get a street route; transit
/// gets times only, and its route is handed to a maps app.
nonisolated enum TravelMode: String, CaseIterable, Codable, Sendable {
  case walk
  case bike
  case car
  case transit

  /// Metres a second for a leg with no real answer. Transit has none: a
  /// straight line says nothing about a timetable.
  var estimateSpeed: Double? {
    switch self {
    case .walk: 1.3
    case .bike: 4.2
    case .car: 7
    case .transit: nil
    }
  }

  /// Whether directions for this mode come with a line to draw.
  var hasLine: Bool { self != .transit }

  /// Google Maps' `travelmode` value.
  var googleTravelMode: String {
    switch self {
    case .walk: "walking"
    case .bike: "bicycling"
    case .car: "driving"
    case .transit: "transit"
    }
  }
}

/// One leg of the day's route: the line, its length, and the time it takes.
nonisolated struct RouteLeg: Equatable, Sendable {
  /// The line to draw. Two points for an estimate; empty for transit, which
  /// has times only.
  var coordinates: [CLLocationCoordinate2D]
  var meters: Double
  /// Nil when nothing can say: an estimated transit leg.
  var seconds: TimeInterval?
  /// A straight line with a "~" time, standing in for an answer that did not
  /// come. Drawn dashed.
  var isEstimate = false

  static func == (a: RouteLeg, b: RouteLeg) -> Bool {
    a.meters == b.meters && a.seconds == b.seconds && a.isEstimate == b.isEstimate
      && a.coordinates.elementsEqual(b.coordinates) { $0.latitude == $1.latitude && $0.longitude == $1.longitude }
  }
}

/// The stand-in for a leg with no real answer: the straight-line distance
/// times 1.3, at the mode's usual speed. The same numbers as the web.
nonisolated enum RouteEstimate {
  static let detour = 1.3
  private static let earthRadius = 6_371_000.0

  static func leg(from: CLLocationCoordinate2D, to: CLLocationCoordinate2D, mode: TravelMode) -> RouteLeg {
    let meters = haversine(from, to) * detour
    return RouteLeg(coordinates: [from, to], meters: meters, seconds: mode.estimateSpeed.map { meters / $0 }, isEstimate: true)
  }

  static func haversine(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
    let lat1 = a.latitude * .pi / 180
    let lat2 = b.latitude * .pi / 180
    let dLat = lat2 - lat1
    let dLon = (b.longitude - a.longitude) * .pi / 180
    let h = sin(dLat / 2) * sin(dLat / 2) + cos(lat1) * cos(lat2) * sin(dLon / 2) * sin(dLon / 2)
    return 2 * earthRadius * asin(min(1, sqrt(h)))
  }
}

/// A route's legs summed.
nonisolated struct RouteTotals: Equatable, Sendable {
  var meters: Double
  /// Nil when some leg has no time.
  var seconds: TimeInterval?
  /// Some leg is an estimate, so the total reads "~".
  var isEstimate: Bool

  init(_ legs: [RouteLeg]) {
    meters = legs.reduce(0) { $0 + $1.meters }
    seconds = legs.reduce(into: TimeInterval?.some(0)) { total, leg in
      total = if let sum = total, let seconds = leg.seconds { sum + seconds } else { nil }
    }
    isEstimate = legs.contains(where: \.isEstimate)
  }
}
