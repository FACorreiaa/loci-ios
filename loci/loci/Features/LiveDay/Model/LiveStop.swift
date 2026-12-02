import CoreLocation
import Foundation
import LociConnectProto

/// Whether a stop is still to see. An unmarked stop is open.
nonisolated enum LiveStopStatus: String, Codable, Sendable {
  case open
  case done
  case skipped

  init(_ status: Loci_Trip_TripStopStatus) {
    switch status {
    case .done: self = .done
    case .skipped: self = .skipped
    case .open, .unspecified, .UNRECOGNIZED: self = .open
    }
  }

  /// What MarkStop is sent. Never unspecified: the server refuses it.
  var proto: Loci_Trip_TripStopStatus {
    switch self {
    case .open: .open
    case .done: .done
    case .skipped: .skipped
    }
  }
}

/// `TripStop.locked` is not in the released proto yet. Until it is, no stop
/// is locked; after the release this is the one line to change.
nonisolated enum LiveStopLock {
  static func isLocked(_ stop: Loci_Trip_TripStop) -> Bool { false }
}

/// One stop of the day as the live day screen shows it.
nonisolated struct LiveStop: Identifiable, Equatable, Sendable {
  let id: String
  let name: String
  let status: LiveStopStatus
  /// The place to route to, with its gaps filled from the stop
  /// (`DayTimeline.place`). Nil when nothing says where the stop is: it stays
  /// in the list and gets no leg.
  let place: Loci_Poi_POIDetailedInfo?
  let isLocked: Bool
  /// Its position could not be vouched for; legs to it are dashed.
  let isDoubtful: Bool
  let cityName: String
  let stop: Loci_Trip_TripStop

  var coordinate: CLLocationCoordinate2D? {
    place.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
  }

  /// Open and somewhere: the route visits it.
  var isOnRoute: Bool { status == .open && place != nil }
}

/// A day of a trip as the live day screen reads it (web: lib/liveday).
nonisolated struct LiveDayModel: Equatable, Sendable {
  let tripID: String
  let dayID: String
  let dayNumber: Int
  /// The day's city, which is the trip's own when the day names none.
  let cityName: String
  /// Every stop of the day, in the day's order.
  let stops: [LiveStop]
  /// The stay in the day's city, when it has a position.
  let hotel: LiveHotel?

  /// Nil when the trip has no such day. `statuses` are ticks made on this
  /// phone that the trip in hand does not carry yet.
  init?(trip: Loci_Trip_TripDraft, dayID: String, statuses: [String: LiveStopStatus] = [:]) {
    guard let day = trip.days.first(where: { $0.id == dayID }) else { return nil }
    let city = day.cityName.isEmpty ? trip.cityName : day.cityName
    let doubtful = DoubtfulPosition.stopIDs(in: trip)
    tripID = trip.id
    self.dayID = dayID
    dayNumber = Int(day.dayNumber)
    cityName = city
    stops = TripOrder.stops(of: day).map { stop in
      let place = DayTimeline.place(of: stop, cityName: city)
      return LiveStop(
        id: stop.id,
        name: stop.name.isEmpty ? place?.name ?? "" : stop.name,
        status: statuses[stop.id] ?? LiveStopStatus(stop.status),
        place: place,
        isLocked: LiveStopLock.isLocked(stop),
        isDoubtful: doubtful.contains(stop.id),
        cityName: city,
        stop: stop
      )
    }
    hotel = LiveHotel(trip: trip, cityName: city)
  }

  /// The stops the route visits, in order.
  var routeStops: [LiveStop] { stops.filter(\.isOnRoute) }

  /// Nothing is left to see. A day with no stops is not done, only empty.
  var isAllDone: Bool { !stops.isEmpty && stops.allSatisfy { $0.status != .open } }
}

/// Where the trip sleeps in a city.
nonisolated struct LiveHotel: Equatable, Sendable {
  let name: String
  let latitude: Double
  let longitude: Double

  var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }

  init(name: String, latitude: Double, longitude: Double) {
    self.name = name
    self.latitude = latitude
    self.longitude = longitude
  }

  /// Nil when the trip has no stay in the city, or the stay has no position.
  init?(trip: Loci_Trip_TripDraft, cityName: String) {
    let want = TripBackedDays.normalized(cityName)
    let stay = trip.stays.first { stay in
      TripBackedDays.normalized(stay.cityName) == want && stay.hasLatitude && stay.hasLongitude && (stay.latitude != 0 || stay.longitude != 0)
    }
    guard let stay else { return nil }
    self.init(name: stay.name, latitude: stay.latitude, longitude: stay.longitude)
  }
}

/// Which stops have a position nobody could vouch for.
///
/// The server's map covers only Portugal and Spain and answers NOT_FOUND for
/// every stop elsewhere. So a stop is flagged only when another stop in the
/// same city was found: that proves the map covers the city, and the miss is
/// about this stop.
nonisolated enum DoubtfulPosition {
  /// A stored place this far from the stop's own pin has moved far.
  static let movedFarMeters = 500.0

  static func stopIDs(in trip: Loci_Trip_TripDraft) -> Set<String> {
    var byCity: [String: [Loci_Trip_TripStop]] = [:]
    for day in trip.days {
      let city = TripBackedDays.normalized(day.cityName.isEmpty ? trip.cityName : day.cityName)
      byCity[city, default: []].append(contentsOf: day.stops)
    }
    var flagged: Set<String> = []
    for stops in byCity.values {
      let checked = stops.filter { $0.hasCheck && $0.check.status == .checked }.map(\.id)
      for stop in stops where isSuspect(stop) && checked.contains(where: { $0 != stop.id }) {
        flagged.insert(stop.id)
      }
    }
    return flagged
  }

  static func isSuspect(_ stop: Loci_Trip_TripStop) -> Bool {
    (stop.hasCheck && stop.check.status == .notFound) || placeMovedFar(stop)
  }

  /// The stop's stored place and the stop's own pin disagree by a long way.
  /// The proto has no field that says a place was moved, so this is read from
  /// the two positions a stop carries.
  static func placeMovedFar(_ stop: Loci_Trip_TripStop) -> Bool {
    guard stop.hasPoi, stop.poi.hasLatitude, stop.poi.hasLongitude, stop.poi.latitude != 0 || stop.poi.longitude != 0,
      stop.hasLatitude, stop.hasLongitude, stop.latitude != 0 || stop.longitude != 0
    else { return false }
    let place = CLLocationCoordinate2D(latitude: stop.poi.latitude, longitude: stop.poi.longitude)
    let pin = CLLocationCoordinate2D(latitude: stop.latitude, longitude: stop.longitude)
    return RouteEstimate.haversine(place, pin) > movedFarMeters
  }
}

/// Reading and rearranging the stops of a trip's days, without the server.
nonisolated enum TripOrder {
  /// A day's stops in order.
  static func stops(of day: Loci_Trip_TripDay) -> [Loci_Trip_TripStop] {
    day.stops.enumerated().sorted { a, b in
      a.element.orderIndex == b.element.orderIndex ? a.offset < b.offset : a.element.orderIndex < b.element.orderIndex
    }.map(\.element)
  }

  static func stopIDs(dayID: String, in trip: Loci_Trip_TripDraft) -> [String]? {
    trip.days.first { $0.id == dayID }.map { stops(of: $0).map(\.id) }
  }

  static func dayID(ofStop stopID: String, in trip: Loci_Trip_TripDraft) -> String? {
    trip.days.first { $0.stops.contains { $0.id == stopID } }?.id
  }

  /// The trip with one day's stops in `ids` order. Ids the day does not have
  /// are ignored; stops `ids` leaves out go last, in their old order.
  static func applying(order ids: [String], dayID: String, to trip: Loci_Trip_TripDraft) -> Loci_Trip_TripDraft {
    guard let index = trip.days.firstIndex(where: { $0.id == dayID }) else { return trip }
    let current = stops(of: trip.days[index])
    let byID = Dictionary(current.map { ($0.id, $0) }) { first, _ in first }
    var seen: Set<String> = []
    var ordered = ids.compactMap { id in seen.insert(id).inserted ? byID[id] : nil }
    ordered += current.filter { !seen.contains($0.id) }
    var next = trip
    next.days[index].stops = renumbered(ordered)
    return next
  }

  /// The trip with a stop taken to `toIndex` of a day, its own or another.
  static func applyingMove(stopID: String, toDayID: String, toIndex: Int, to trip: Loci_Trip_TripDraft) -> Loci_Trip_TripDraft {
    guard let from = trip.days.firstIndex(where: { $0.stops.contains { $0.id == stopID } }),
      let to = trip.days.firstIndex(where: { $0.id == toDayID })
    else { return trip }
    var next = trip
    var source = stops(of: next.days[from])
    guard let at = source.firstIndex(where: { $0.id == stopID }) else { return trip }
    let stop = source.remove(at: at)
    if from == to {
      source.insert(stop, at: min(max(toIndex, 0), source.count))
      next.days[from].stops = renumbered(source)
      return next
    }
    var target = stops(of: next.days[to])
    target.insert(stop, at: min(max(toIndex, 0), target.count))
    next.days[from].stops = renumbered(source)
    next.days[to].stops = renumbered(target)
    return next
  }

  /// `ids` with one stop taken to `toIndex`, counted once it is lifted out.
  static func dropping(_ stopID: String, at toIndex: Int, in ids: [String]) -> [String] {
    guard let from = ids.firstIndex(of: stopID) else { return ids }
    var next = ids
    next.remove(at: from)
    next.insert(stopID, at: min(max(toIndex, 0), next.count))
    return next
  }

  private static func renumbered(_ stops: [Loci_Trip_TripStop]) -> [Loci_Trip_TripStop] {
    stops.enumerated().map { index, stop in
      var stop = stop
      stop.orderIndex = Int32(index)
      return stop
    }
  }
}
