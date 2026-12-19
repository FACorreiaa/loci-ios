import CoreLocation

/// One location fix shared by everything Discover loads at once (the place
/// hero and Here now), so opening the tab does not run two 8-second fetches.
/// Never asks for permission: without it there is no fix.
actor SharedFix {
  static let shared = SharedFix()

  /// A fix is reused for this long: Discover is a glance, not a walk.
  private let maxAge: Duration = .seconds(120)
  private var pending: Task<CLLocationCoordinate2D?, Never>?
  private var startedAt: ContinuousClock.Instant?

  nonisolated static var isAuthorized: Bool {
    let status = CLLocationManager().authorizationStatus
    return status == .authorizedWhenInUse || status == .authorizedAlways
  }

  /// The device's position, or nil without permission or a fix in 8 seconds.
  func coordinate() async -> CLLocationCoordinate2D? {
    guard Self.isAuthorized else { return nil }
    if let pending, let startedAt, ContinuousClock.now - startedAt < maxAge { return await pending.value }
    let task = Task<CLLocationCoordinate2D?, Never> { try? await CurrentLocation.fetch(timeout: .seconds(8)) }
    pending = task
    startedAt = .now
    let fix = await task.value
    // A failed fix is not kept: the next load tries again.
    if fix == nil { pending = nil }
    return fix
  }
}
