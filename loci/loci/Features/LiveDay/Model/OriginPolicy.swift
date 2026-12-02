import CoreLocation
import Foundation

/// Where the traveller asked the route to start.
nonisolated enum OriginChoice: Codable, Equatable, Sendable {
  case myLocation
  case hotel
  /// A stop of the day.
  case stop(id: String)
  /// A place found by search.
  case place(name: String, latitude: Double, longitude: Double)
  /// A point picked on the map.
  case mapPoint(latitude: Double, longitude: Double)
}

/// What the phone knows about where it is.
nonisolated enum LocationFix: Equatable, Sendable {
  /// Permission is not granted.
  case denied
  /// Granted, no fix yet.
  case locating
  case at(latitude: Double, longitude: Double)

  var coordinate: CLLocationCoordinate2D? {
    if case let .at(latitude, longitude) = self { return CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }
    return nil
  }
}

/// Why "my location" was asked for and something else is used.
nonisolated enum OriginFallback: Equatable, Sendable {
  case denied
  case farAway
  case locating

  var message: String {
    switch self {
    case .denied: String(localized: "Location is off, so the route starts elsewhere.")
    case .farAway: String(localized: "You're far from today's stops, so the route starts elsewhere.")
    case .locating: String(localized: "Still finding you. The route starts elsewhere for now.")
    }
  }
}

/// The start the route actually uses.
nonisolated struct ResolvedOrigin: Equatable, Sendable {
  /// What the start is. Not always what was asked for.
  let choice: OriginChoice
  let name: String
  let latitude: Double
  let longitude: Double
  /// The traveller chose this start; false when the default picked it.
  let isExplicit: Bool
  /// Set when the traveller asked for "my location" and did not get it.
  let fallback: OriginFallback?

  var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }

  var isMyLocation: Bool { choice == .myLocation }

  /// The stop the route begins at, when the start is one of the day's stops.
  var stopID: String? {
    if case .stop(let id) = choice { return id }
    return nil
  }
}

/// Where the day's route starts (web: lib/liveday/origin.ts). Pure.
///
/// Default: my location when it is granted and within 30 km of the nearest
/// stop of the day; else the trip's hotel when it has a position; else the
/// first stop of the route. An explicit choice wins while it still resolves.
nonisolated enum OriginPolicy {
  /// Further than this from every stop, "my location" is not a useful start.
  static let maxDistanceMeters = 30_000.0

  /// Nil only when nothing can start a route: no usable choice, no location,
  /// no hotel, and no open stop with a position.
  static func resolve(explicit: OriginChoice?, location: LocationFix, hotel: LiveHotel?, stops: [LiveStop]) -> ResolvedOrigin? {
    switch explicit {
    case .myLocation:
      let state = myLocation(location, stops: stops)
      if let coordinate = state.coordinate { return here(coordinate, isExplicit: true) }
      return fallbackStart(hotel: hotel, stops: stops, because: state.fallback)
    case .hotel:
      if let hotel { return start(.hotel, hotel.name, hotel.coordinate, isExplicit: true) }
    case .stop(let id):
      if let stop = stops.first(where: { $0.id == id }), let coordinate = stop.coordinate {
        return start(.stop(id: id), stop.name, coordinate, isExplicit: true)
      }
    case let .place(name, latitude, longitude):
      if latitude != 0 || longitude != 0 {
        let choice = OriginChoice.place(name: name, latitude: latitude, longitude: longitude)
        return start(choice, name, .init(latitude: latitude, longitude: longitude), isExplicit: true)
      }
    case let .mapPoint(latitude, longitude):
      if latitude != 0 || longitude != 0 {
        let name = String(localized: "Point on the map")
        return start(.mapPoint(latitude: latitude, longitude: longitude), name, .init(latitude: latitude, longitude: longitude), isExplicit: true)
      }
    case nil:
      break
    }
    // No choice, or one that no longer resolves (the stop was removed).
    if let coordinate = myLocation(location, stops: stops).coordinate { return here(coordinate, isExplicit: false) }
    return fallbackStart(hotel: hotel, stops: stops, because: nil)
  }

  /// The fix when it is usable as a start, else why it is not.
  static func myLocation(_ location: LocationFix, stops: [LiveStop]) -> (coordinate: CLLocationCoordinate2D?, fallback: OriginFallback?) {
    switch location {
    case .denied: return (nil, .denied)
    case .locating: return (nil, .locating)
    case .at:
      guard let here = location.coordinate else { return (nil, .locating) }
      let nearest = stops.compactMap(\.coordinate).map { RouteEstimate.haversine(here, $0) }.min()
      // With no stop to measure from there is nothing to be far from.
      if let nearest, nearest > maxDistanceMeters { return (nil, .farAway) }
      return (here, nil)
    }
  }

  private static func fallbackStart(hotel: LiveHotel?, stops: [LiveStop], because fallback: OriginFallback?) -> ResolvedOrigin? {
    if let hotel { return start(.hotel, hotel.name, hotel.coordinate, isExplicit: false, fallback: fallback) }
    guard let first = stops.first(where: \.isOnRoute), let coordinate = first.coordinate else { return nil }
    return start(.stop(id: first.id), first.name, coordinate, isExplicit: false, fallback: fallback)
  }

  private static func here(_ coordinate: CLLocationCoordinate2D, isExplicit: Bool) -> ResolvedOrigin {
    start(.myLocation, String(localized: "My location"), coordinate, isExplicit: isExplicit)
  }

  private static func start(
    _ choice: OriginChoice,
    _ name: String,
    _ coordinate: CLLocationCoordinate2D,
    isExplicit: Bool,
    fallback: OriginFallback? = nil
  ) -> ResolvedOrigin {
    ResolvedOrigin(
      choice: choice,
      name: name,
      latitude: coordinate.latitude,
      longitude: coordinate.longitude,
      isExplicit: isExplicit,
      fallback: fallback
    )
  }
}

/// What the traveller chose for one trip day: the start, when they chose one,
/// and the travel mode.
nonisolated struct LiveDayPreference: Codable, Equatable, Sendable {
  var origin: OriginChoice?
  var mode = TravelMode.walk
}

/// The start and mode of each trip day, kept on the device.
nonisolated struct OriginStore: @unchecked Sendable {
  static let key = "loci_live_day_preferences"
  /// Days kept; the ones touched longest ago go first.
  static let limit = 200

  private struct Entry: Codable {
    var preference: LiveDayPreference
    var savedAt: Date
  }

  var defaults: UserDefaults = .standard

  func preference(tripID: String, dayID: String) -> LiveDayPreference {
    entries()[Self.id(tripID, dayID)]?.preference ?? LiveDayPreference()
  }

  func save(_ preference: LiveDayPreference, tripID: String, dayID: String, now: Date = Date()) {
    var all = entries()
    all[Self.id(tripID, dayID)] = Entry(preference: preference, savedAt: now)
    if all.count > Self.limit {
      let keep = all.sorted { $0.value.savedAt > $1.value.savedAt }.prefix(Self.limit)
      all = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
    }
    if let data = try? JSONEncoder().encode(all) { defaults.set(data, forKey: Self.key) }
  }

  private func entries() -> [String: Entry] {
    defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) } ?? [:]
  }

  private static func id(_ tripID: String, _ dayID: String) -> String { "\(tripID):\(dayID)" }
}
