import CoreLocation
import Foundation
import MapKit

/// What a leg is cached under: where it starts, where it ends, and how it is
/// travelled. Coordinates are rounded to five decimals (about a metre), so a
/// stop read twice with float noise is the same leg.
nonisolated struct LegKey: Hashable, Sendable {
  let fromLatitude: Int
  let fromLongitude: Int
  let toLatitude: Int
  let toLongitude: Int
  let mode: TravelMode

  init(from: CLLocationCoordinate2D, to: CLLocationCoordinate2D, mode: TravelMode) {
    fromLatitude = Self.rounded(from.latitude)
    fromLongitude = Self.rounded(from.longitude)
    toLatitude = Self.rounded(to.latitude)
    toLongitude = Self.rounded(to.longitude)
    self.mode = mode
  }

  private static func rounded(_ degrees: Double) -> Int { Int((degrees * 100_000).rounded()) }
}

/// Why a directions call gave no leg.
nonisolated enum DirectionsError: Error, Equatable, Sendable {
  /// The provider refused because the app asked too often. `after` is how
  /// many seconds it says to wait; 0 when it does not say.
  case throttled(after: TimeInterval = 0)
  case failed
}

/// The legs of the day's route, fetched once each.
///
/// Apple throttles an app at about 50 directions requests a minute, and a day
/// of ten stops in four modes is forty. So: a leg is cached by `LegKey`, which
/// means a reorder fetches only the legs it changed; callers asking for a leg
/// already on its way share that one request; requests are kept under a
/// budget per minute; and after a throttled answer nothing is asked for at
/// least a minute, or for as long as the provider says.
///
/// A leg that fails, or that cannot be asked for now, comes back at once as an
/// estimate (`RouteEstimate`) and is not stored, so a later ask tries again.
actor RouteLegCache {
  typealias Directions = @Sendable (CLLocationCoordinate2D, CLLocationCoordinate2D, TravelMode) async throws(DirectionsError) -> RouteLeg

  nonisolated struct Pacing: Sendable {
    /// Requests allowed in any `window`. Under Apple's 50 with room to spare.
    var limit = 40
    var window: TimeInterval = 60
    /// The least time nothing is asked after a throttled answer.
    var backoff: TimeInterval = 60
  }

  static let shared = RouteLegCache()

  private let directions: Directions
  private let pacing: Pacing
  private let now: @Sendable () -> Date
  private let sleep: @Sendable (TimeInterval) async -> Void

  private var stored: [LegKey: RouteLeg] = [:]
  private var inFlight: [LegKey: Task<RouteLeg, Never>] = [:]
  /// When each request in the current window was made.
  private var sent: [Date] = []
  private var throttledUntil: Date?

  init(
    directions: @escaping Directions = RouteLegCache.appleMaps,
    pacing: Pacing = Pacing(),
    now: @escaping @Sendable () -> Date = { Date() },
    sleep: @escaping @Sendable (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) }
  ) {
    self.directions = directions
    self.pacing = pacing
    self.now = now
    self.sleep = sleep
  }

  /// The leg, from the cache or the provider. Never fails: a leg nobody could
  /// answer for is an estimate.
  func leg(from: CLLocationCoordinate2D, to: CLLocationCoordinate2D, mode: TravelMode) async -> RouteLeg {
    let key = LegKey(from: from, to: to, mode: mode)
    if let hit = stored[key] { return hit }
    if let running = inFlight[key] { return await running.value }
    // Not a child of the caller: one caller giving up must not take the
    // answer away from the others waiting on it.
    let task = Task { await fetch(key, from: from, to: to, mode: mode) }
    inFlight[key] = task
    return await task.value
  }

  /// A real answer already in hand. Estimates are never stored.
  func cached(_ key: LegKey) -> RouteLeg? { stored[key] }

  /// Seconds until the provider may be asked again after a throttled answer.
  /// Nil when it may be asked now.
  func throttleWait() -> TimeInterval? {
    guard let throttledUntil else { return nil }
    let wait = throttledUntil.timeIntervalSince(now())
    return wait > 0 ? wait : nil
  }

  private func fetch(_ key: LegKey, from: CLLocationCoordinate2D, to: CLLocationCoordinate2D, mode: TravelMode) async -> RouteLeg {
    defer { inFlight[key] = nil }
    guard await waitForTurn() else { return RouteEstimate.leg(from: from, to: to, mode: mode) }
    do {
      let leg = try await directions(from, to, mode)
      stored[key] = leg
      return leg
    } catch {
      if case .throttled(let after) = error {
        throttledUntil = max(throttledUntil ?? .distantPast, now().addingTimeInterval(max(after, pacing.backoff)))
      }
      return RouteEstimate.leg(from: from, to: to, mode: mode)
    }
  }

  /// Returns once a request may go out, and counts it against the window.
  /// False while the provider has said to wait.
  private func waitForTurn() async -> Bool {
    while true {
      guard throttleWait() == nil else { return false }
      let time = now()
      sent.removeAll { time.timeIntervalSince($0) >= pacing.window }
      guard sent.count >= pacing.limit, let oldest = sent.first else {
        sent.append(time)
        return true
      }
      await sleep(pacing.window - time.timeIntervalSince(oldest))
    }
  }

  /// Apple's directions. Free, no key. Transit has no route to draw, only a
  /// time, which `calculateETA` gives.
  static let appleMaps: Directions = { from, to, mode throws(DirectionsError) in
    try await appleLeg(from: from, to: to, mode: mode)
  }

  @MainActor private static func appleLeg(
    from: CLLocationCoordinate2D,
    to: CLLocationCoordinate2D,
    mode: TravelMode
  ) async throws(DirectionsError) -> RouteLeg {
    let request = MKDirections.Request()
    request.source = MKMapItem(location: CLLocation(latitude: from.latitude, longitude: from.longitude), address: nil)
    request.destination = MKMapItem(location: CLLocation(latitude: to.latitude, longitude: to.longitude), address: nil)
    request.transportType = transportType(mode)
    do {
      if mode == .transit {
        let eta = try await MKDirections(request: request).calculateETA()
        return RouteLeg(coordinates: [], meters: eta.distance, seconds: eta.expectedTravelTime)
      }
      guard let route = try await MKDirections(request: request).calculate().routes.first else { throw DirectionsError.failed }
      return RouteLeg(coordinates: route.polyline.coordinates, meters: route.distance, seconds: route.expectedTravelTime)
    } catch let error as MKError where error.code == .loadingThrottled {
      throw .throttled(after: throttleSeconds(in: error.userInfo))
    } catch {
      throw .failed
    }
  }

  /// How long MapKit says to wait: `timeUntilReset`, beside or inside the
  /// details it attaches to a throttled answer. 0 when it does not say.
  static func throttleSeconds(in userInfo: [String: Any]) -> TimeInterval {
    let inner = userInfo["MKErrorGEOErrorUserInfo"] as? [String: Any]
    return ((inner?["timeUntilReset"] ?? userInfo["timeUntilReset"]) as? NSNumber)?.doubleValue ?? 0
  }

  private static func transportType(_ mode: TravelMode) -> MKDirectionsTransportType {
    switch mode {
    case .walk: .walking
    case .bike: .cycling
    case .car: .automobile
    case .transit: .transit
    }
  }
}
