import CoreLocation
import Foundation
import MapKit

/// Handing the day's route to a maps app (web: lib/liveday/maps-handoff.ts).
nonisolated enum MapsHandoff {
  /// Where a Google Maps link will open, which decides how many waypoints it
  /// may carry.
  enum Surface: Sendable {
    /// Google Maps in a phone's browser: what a link opens when the app is
    /// not installed.
    case mobileBrowser
    /// The Google Maps app, or a desktop browser.
    case app

    var maxWaypoints: Int {
      switch self {
      case .mobileBrowser: 3
      case .app: 9
      }
    }
  }

  struct GoogleLink: Equatable, Sendable {
    let url: URL
    /// How many of the day's stops the link carries.
    let stopsSent: Int
    /// How many it leaves for a later link.
    let stopsLeftOut: Int

    /// Said next to the button when the link does not carry the whole day.
    var note: String? {
      guard stopsLeftOut > 0 else { return nil }
      return stopsSent == 1 ? String(localized: "Opens the next stop") : String(localized: "Opens the next \(stopsSent) stops")
    }
  }

  /// A directions link from the start through `stops`, the stops still to
  /// reach in order (`LiveRoute.destinations`). Nil when there are none.
  ///
  /// The origin is left out when the start is "my location", so Maps uses the
  /// device's own. Transit takes one leg, because Google ignores waypoints
  /// for transit: the start to the next stop.
  static func google(origin: ResolvedOrigin?, stops: [LiveStop], mode: TravelMode, surface: Surface) -> GoogleLink? {
    let points = stops.compactMap(\.coordinate)
    guard !points.isEmpty else { return nil }
    let sent = Array(points.prefix(mode == .transit ? 1 : surface.maxWaypoints + 1))
    guard let destination = sent.last else { return nil }

    var query = "api=1"
    if let origin, !origin.isMyLocation { query += "&origin=\(pair(origin.coordinate))" }
    query += "&destination=\(pair(destination))"
    let via = sent.dropLast().map(pair).joined(separator: "%7C")
    if !via.isEmpty { query += "&waypoints=\(via)" }
    query += "&travelmode=\(mode.googleTravelMode)"
    guard let url = URL(string: "https://www.google.com/maps/dir/?\(query)") else { return nil }
    return GoogleLink(url: url, stopsSent: sent.count, stopsLeftOut: points.count - sent.count)
  }

  struct Place: Equatable, Sendable {
    let name: String
    let latitude: Double
    let longitude: Double
  }

  /// What Apple Maps is asked for: directions to one place, from the start
  /// or from where the phone is.
  struct AppleRoute: Equatable, Sendable {
    /// Nil when the start is "my location": Maps then starts from the device.
    let origin: Place?
    let destination: Place
    /// A `MKLaunchOptionsDirectionsMode…` value.
    let directionsMode: String
  }

  /// The next leg for Apple Maps: the start to the next stop still to reach.
  /// One leg at a time, since Maps takes directions between two places. Nil
  /// for bike, which this hand-off does not offer, and when no stop is left.
  static func apple(origin: ResolvedOrigin?, stops: [LiveStop], mode: TravelMode) -> AppleRoute? {
    guard let directionsMode = appleDirectionsMode(mode), let next = stops.first(where: { $0.coordinate != nil }),
      let coordinate = next.coordinate
    else { return nil }
    var start: Place?
    if let origin, !origin.isMyLocation {
      start = Place(name: origin.name, latitude: origin.latitude, longitude: origin.longitude)
    }
    return AppleRoute(
      origin: start,
      destination: Place(name: next.name, latitude: coordinate.latitude, longitude: coordinate.longitude),
      directionsMode: directionsMode
    )
  }

  static func appleDirectionsMode(_ mode: TravelMode) -> String? {
    switch mode {
    case .walk: MKLaunchOptionsDirectionsModeWalking
    case .car: MKLaunchOptionsDirectionsModeDriving
    case .transit: MKLaunchOptionsDirectionsModeTransit
    case .bike: nil
    }
  }

  /// Opens Apple Maps with the route. False when Maps would not open.
  @MainActor @discardableResult static func open(_ route: AppleRoute) -> Bool {
    func item(_ place: Place) -> MKMapItem {
      let item = MKMapItem(location: CLLocation(latitude: place.latitude, longitude: place.longitude), address: nil)
      item.name = place.name
      return item
    }
    let items = [route.origin.map(item) ?? .forCurrentLocation(), item(route.destination)]
    return MKMapItem.openMaps(with: items, launchOptions: [MKLaunchOptionsDirectionsModeKey: route.directionsMode])
  }

  private static func pair(_ coordinate: CLLocationCoordinate2D) -> String { "\(coordinate.latitude),\(coordinate.longitude)" }
}
