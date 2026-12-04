import CoreLocation
import Foundation
import Observation

/// Whether the app may know where the phone is.
nonisolated enum LocationAccess: Equatable, Sendable {
  case granted
  /// Never asked. The live day does not ask by itself: the From row offers it.
  case undetermined
  case denied
}

/// Where the phone is, for the live day. A value of closures so previews and
/// tests hand in their own.
nonisolated struct LiveDayLocationClient: Sendable {
  /// A fix, and the reading behind it, which a tick is sent with.
  struct Reading: Sendable {
    var fix: LocationFix
    var location: CLLocation?

    static let denied = Reading(fix: .denied)

    static func at(_ location: CLLocation) -> Reading {
      Reading(fix: .at(latitude: location.coordinate.latitude, longitude: location.coordinate.longitude), location: location)
    }
  }

  var access: @Sendable () -> LocationAccess
  /// Fixes for as long as someone listens. Only asked for once access is
  /// granted, so it never raises the permission prompt.
  var fixes: @Sendable () -> AsyncStream<Reading>
  /// Asks for permission the way the rest of the app does. Only from a tap.
  var request: @Sendable () async -> LocationAccess

  static let live = LiveDayLocationClient(
    access: { access(CLLocationManager().authorizationStatus) },
    fixes: {
      AsyncStream { continuation in
        let task = Task {
          // The route looks again every 75 m: an ordinary fix will do.
          do {
            for try await update in CLLocationUpdate.liveUpdates() {
              if update.authorizationDenied || update.authorizationDeniedGlobally {
                continuation.yield(.denied)
              } else if let location = update.location {
                continuation.yield(.at(location))
              }
            }
          } catch {}
          continuation.finish()
        }
        continuation.onTermination = { _ in task.cancel() }
      }
    },
    request: {
      _ = try? await CurrentLocation.fetch()
      return access(CLLocationManager().authorizationStatus)
    }
  )

  /// A phone that stands still, for previews.
  static func fixed(_ fix: LocationFix, access: LocationAccess = .granted) -> LiveDayLocationClient {
    LiveDayLocationClient(
      access: { access },
      fixes: {
        AsyncStream { continuation in
          continuation.yield(Reading(fix: fix))
          continuation.finish()
        }
      },
      request: { access }
    )
  }

  static func access(_ status: CLAuthorizationStatus) -> LocationAccess {
    switch status {
    case .authorizedAlways, .authorizedWhenInUse: .granted
    case .notDetermined: .undetermined
    default: .denied
    }
  }
}

/// Feeds the phone's position to the live day while its screen is up.
@Observable @MainActor final class LiveDayLocation {
  private(set) var access: LocationAccess
  /// The traveller tapped "Use my location" and the answer is on its way.
  private(set) var isAsking = false

  @ObservationIgnored private let client: LiveDayLocationClient

  init(client: LiveDayLocationClient = .live) {
    self.client = client
    access = client.access()
  }

  /// Runs for as long as the screen shows; the screen's task cancels it, and
  /// the updates stop with it. Without permission it says so and returns:
  /// opening the screen never raises the prompt.
  func follow(into store: LiveDayStore) async {
    access = client.access()
    guard access == .granted else {
      store.updateLocation(.denied)
      return
    }
    for await reading in client.fixes() {
      store.updateLocation(reading.fix, reading: reading.location)
      if reading.fix == .denied { access = .denied }
    }
  }

  /// The system prompt, from the From row's button.
  func ask() async {
    guard !isAsking else { return }
    isAsking = true
    defer { isAsking = false }
    access = await client.request()
  }
}
