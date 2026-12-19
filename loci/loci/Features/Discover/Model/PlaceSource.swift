import CoreLocation
import Foundation
import LociConnectProto

/// Which place the Discover hero is about (web: lib/dashboard/place-source.ts).
/// In order: where the traveller stands, but only when location is already
/// granted; today's trip day, else an upcoming trip; the profile city. With
/// none, the hero asks, and there is never a stand-in city.
nonisolated enum PlaceSource: Equatable, Sendable {
  /// Rounded to two decimals (about 1 km), as the server keys it.
  case device(latitude: Double, longitude: Double)
  case trip(cityID: String?, cityName: String)
  case profile(cityName: String, countryCode: String?)
  case nowhere

  /// The cache and staleness key: the same place gives the same key.
  var key: String {
    switch self {
    case let .device(lat, lon): "device:\(String(format: "%.2f,%.2f", lat, lon))"
    case let .trip(id, name): "trip:\(id ?? name.lowercased())"
    case let .profile(name, country): "profile:\(name.lowercased()):\(country?.uppercased() ?? "")"
    case .nowhere: "nowhere"
    }
  }

  var isDevice: Bool {
    if case .device = self { return true }
    return false
  }

  /// The request for this place, or nil for `.nowhere`. Every request carries the
  /// device's zone so the server can name the place's day boundaries; a city
  /// id is sent only when it is one, and a country only as two letters.
  func request(deviceTimeZone: String = TimeZone.current.identifier) -> Loci_Localcontext_GetPlaceBriefRequest? {
    var request = Loci_Localcontext_GetPlaceBriefRequest()
    switch self {
    case let .device(lat, lon):
      var fix = Loci_Localcontext_PlaceCoordinates()
      fix.latitude = lat
      fix.longitude = lon
      request.where = .device(fix)
    case let .trip(id, name):
      if let id, Self.isCityID(id) { request.where = .cityID(id) } else { request.where = .cityName(name) }
    case let .profile(name, country):
      request.where = .cityName(name)
      if let country { request.countryCode = country }
    case .nowhere:
      return nil
    }
    if !deviceTimeZone.isEmpty, deviceTimeZone.count <= 64 { request.deviceTimeZone = deviceTimeZone }
    return request
  }

  /// The server validates `city_id` as a UUID; a name-keyed id would be a 400.
  static func isCityID(_ value: String) -> Bool { UUID(uuidString: value) != nil }

  /// "PT" from a profile's country, which is free text ("Portugal" says nothing).
  static func countryCode(_ value: String) -> String? {
    let trimmed = value.trimmingCharacters(in: .whitespaces)
    guard trimmed.count == 2, trimmed.unicodeScalars.allSatisfy({ CharacterSet.letters.contains($0) && $0.isASCII }) else { return nil }
    return trimmed.uppercased()
  }

  private static func round2(_ value: Double) -> Double { (value * 100).rounded() / 100 }

  private static func city(name: String, id: String?) -> PlaceSource? {
    let trimmed = name.trimmingCharacters(in: .whitespaces)
    guard !trimmed.isEmpty, trimmed.count <= 200 else { return nil }
    return .trip(cityID: id.flatMap { isCityID($0) ? $0 : nil }, cityName: trimmed)
  }

  /// The trip tiers alone: today's day city, then that trip's; else an
  /// upcoming trip's first day, then the trip. A trip kept from the past is
  /// not where the traveller is going.
  static func fromTrips(today: TodayFirst?, continueTrip: ContinueTrip?) -> PlaceSource? {
    if let today {
      if let day = city(name: today.day.cityName, id: today.day.hasCityID ? today.day.cityID : nil) { return day }
      if let trip = city(name: today.trip.cityName, id: today.trip.hasCityID ? today.trip.cityID : nil) { return trip }
    }
    if let continueTrip, continueTrip.kind == .upcoming {
      let first = continueTrip.trip.days.first
      if let first, let day = city(name: first.cityName, id: first.hasCityID ? first.cityID : nil) { return day }
      let trip = continueTrip.trip
      if let source = city(name: trip.cityName, id: trip.hasCityID ? trip.cityID : nil) { return source }
    }
    return nil
  }

  static func pick(
    device: CLLocationCoordinate2D?,
    today: TodayFirst?,
    continueTrip: ContinueTrip?,
    profile: (city: String, country: String)?
  ) -> PlaceSource {
    if let device, CLLocationCoordinate2DIsValid(device) {
      return .device(latitude: round2(device.latitude), longitude: round2(device.longitude))
    }
    if let trip = fromTrips(today: today, continueTrip: continueTrip) { return trip }
    if let profile {
      let name = profile.city.trimmingCharacters(in: .whitespaces)
      if !name.isEmpty, name.count <= 200 { return .profile(cityName: name, countryCode: countryCode(profile.country)) }
    }
    return .nowhere
  }
}
