import CoreLocation
import Foundation
import LociConnectProto

/// One of the other places a trip's search found, for the day map (web:
/// lib/liveday/day-places.ts).
///
/// A trip comes out of a search that found more than the plan: restaurants
/// and bars beside the itinerary, the city's other sights, and hotels when
/// the traveller searched for them.
nonisolated struct DayPlace: Identifiable, Equatable, Sendable {
  enum Kind: String, Sendable {
    case food
    case sight
    case hotel
  }

  /// Unique among the places; the place's own id when it has one.
  let id: String
  let kind: Kind
  let place: Loci_Poi_POIDetailedInfo
  /// The name as it is compared with the trip's stops.
  let key: String

  var name: String { place.name }
  var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: place.latitude, longitude: place.longitude) }

  /// What its pin is called on the map, where the stops' pins go by stop id.
  var pinID: String { Self.pinPrefix + id }
  static let pinPrefix = "place:"

  /// Nil without a name or a position.
  init?(_ place: Loci_Poi_POIDetailedInfo, kind: Kind) {
    var place = place
    place.name = place.name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !place.name.isEmpty, GoogleMapsRoute.hasCoordinate(place) else { return nil }
    key = Self.key(place.name)
    id = place.id.isEmpty ? "\(kind.rawValue):\(key)" : place.id
    self.kind = kind
    self.place = place
  }

  /// A name written in signs only still has to match itself.
  static func key(_ name: String) -> String {
    let key = TripBackedDays.normalized(name)
    return key.isEmpty ? name : key
  }
}

nonisolated enum DayPlaces {
  /// Places further than this from every point of the day are another day's.
  static let nearMeters = 5000.0
  /// Enough to choose from without burying the day's own pins.
  static let limit = 40

  /// Every place a search's answer holds besides its plan, each once.
  static func found(in answer: Loci_Chat_AiCityResponse) -> [DayPlace] {
    let groups: [(DayPlace.Kind, [Loci_Poi_POIDetailedInfo])] = [
      (.food, answer.restaurants),
      (.food, answer.itineraryResponse.restaurants),
      (.food, answer.itineraryResponse.bars),
      (.hotel, answer.hotels),
      (.sight, answer.activities),
      (.sight, answer.pointsOfInterest),
    ]
    return unique(groups.flatMap { kind, list in list.compactMap { DayPlace($0, kind: kind) } })
  }

  /// Each place once, by name and by id: a multi-city trip's searches overlap,
  /// and two places may share a name's id.
  static func unique(_ places: [DayPlace]) -> [DayPlace] {
    var names: Set<String> = []
    var ids: Set<String> = []
    return places.filter { place in
      guard !names.contains(place.key), !ids.contains(place.id) else { return false }
      names.insert(place.key)
      ids.insert(place.id)
      return true
    }
  }

  /// The places worth drawing around `anchors` (the day's stops and its
  /// hotel): near one of them, and not named in `onTrip`. Nearest first.
  static func near(_ anchors: [CLLocationCoordinate2D], among places: [DayPlace], onTrip: Set<String>) -> [DayPlace] {
    guard !anchors.isEmpty else { return [] }
    let near = places.compactMap { place -> (place: DayPlace, meters: Double)? in
      guard !onTrip.contains(place.key),
        let meters = anchors.map({ RouteEstimate.haversine($0, place.coordinate) }).min(), meters <= nearMeters
      else { return nil }
      return (place, meters)
    }
    return near.sorted { $0.meters < $1.meters }.prefix(limit).map(\.place)
  }
}
