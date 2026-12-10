import CoreLocation
import Foundation

/// When a walk on a trip day has reached its stop, so Loci can offer
/// "You're at X. Done?". It never marks anything: it only says when to ask.
///
/// A pin can sit far from the way in to a big site (the middle of Sagrada
/// Família, say), so the end of the drawn walking route counts as well as the
/// pin. One fix is not enough: GPS in a street of tall buildings jumps tens of
/// metres, so two accurate fixes in a row must agree. A fix too vague to say
/// anything is passed over without breaking the run.
///
/// A doubtful stop (its position could not be checked, while others in its
/// city could) is held to the pin alone, and closer: the route there ends
/// wherever the doubtful pin is, so its end proves nothing more.
nonisolated struct ArrivalRule: Equatable, Sendable {
  /// From the stop's pin.
  static let pinMeters: Double = 40
  /// From where the drawn walking route ends.
  static let routeEndMeters: Double = 25
  /// From the pin of a doubtful stop. The route end does not count for one.
  static let doubtfulPinMeters: Double = 25
  /// Fixes in a row that must be close.
  static let fixesNeeded = 2
  /// A fix less sure of itself than this says nothing either way.
  static let worstAccuracy: Double = 35

  private(set) var streak = 0

  /// A new fix. True once the stop is reached; stays true for further close
  /// fixes, so the caller asks once and then forgets the rule (`reset`).
  mutating func ingest(
    _ location: CLLocation,
    pin: CLLocationCoordinate2D,
    routeEnd: CLLocationCoordinate2D?,
    isDoubtful: Bool
  ) -> Bool {
    guard Self.isAccurate(location) else { return streak >= Self.fixesNeeded }
    let here = location.coordinate
    streak = Self.isClose(here, pin: pin, routeEnd: routeEnd, isDoubtful: isDoubtful) ? streak + 1 : 0
    return streak >= Self.fixesNeeded
  }

  /// A new stop is being walked to.
  mutating func reset() { streak = 0 }

  static func isAccurate(_ location: CLLocation) -> Bool {
    (0...worstAccuracy).contains(location.horizontalAccuracy) && CLLocationCoordinate2DIsValid(location.coordinate)
  }

  static func isClose(
    _ here: CLLocationCoordinate2D,
    pin: CLLocationCoordinate2D,
    routeEnd: CLLocationCoordinate2D?,
    isDoubtful: Bool
  ) -> Bool {
    if isDoubtful { return WalkingRoute.distance(here, pin) <= doubtfulPinMeters }
    if WalkingRoute.distance(here, pin) <= pinMeters { return true }
    guard let routeEnd else { return false }
    return WalkingRoute.distance(here, routeEnd) <= routeEndMeters
  }
}
