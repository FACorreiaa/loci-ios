import CoreLocation
import Foundation

/// Where the phone is at the tap of a fix chip, read once and only when the
/// app may already know. It never raises the permission prompt, and the
/// coordinate is never logged: it exists only to go into a `FixDayRequest`.
nonisolated struct FixDayPosition: Sendable {
  /// A reading this young is used as it is.
  static let maxAge: TimeInterval = 60
  /// How long the one fallback read may take.
  static let timeout: Duration = .seconds(3)

  var access: @Sendable () -> LocationAccess
  var fetch: @Sendable (Duration) async throws -> CLLocationCoordinate2D

  static let live = FixDayPosition(
    access: { LiveDayLocationClient.live.access() },
    fetch: { timeout in try await CurrentLocation.fetch(timeout: timeout) }
  )

  /// A fresh live reading, else one short read when access is granted, else
  /// nothing. A timeout and a permission revoked mid-read both mean "no
  /// position": the fix still goes, without one.
  func read(recent: CLLocation?, now: Date = Date()) async -> CLLocationCoordinate2D? {
    if let recent, abs(now.timeIntervalSince(recent.timestamp)) < Self.maxAge {
      return recent.coordinate
    }
    guard access() == .granted else { return nil }
    return try? await fetch(Self.timeout)
  }
}
