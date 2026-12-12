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

/// Whether the traveller wants the stop to keep its place in the day. A server
/// that predates locks says no for every stop.
nonisolated enum LiveStopLock {
  static func isLocked(_ stop: Loci_Trip_TripStop) -> Bool { stop.locked }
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

  /// The server looked for the stop on its map and did not find it. Nothing
  /// else counts: a pin far from the stored place may be one the traveller
  /// put there on purpose.
  static func isSuspect(_ stop: Loci_Trip_TripStop) -> Bool {
    stop.hasCheck && stop.check.status == .notFound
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

  /// The trip without a stop. Unchanged when no day has it.
  static func removing(_ stopID: String, from trip: Loci_Trip_TripDraft) -> Loci_Trip_TripDraft {
    guard let index = trip.days.firstIndex(where: { $0.stops.contains { $0.id == stopID } }) else { return trip }
    var next = trip
    next.days[index].stops = renumbered(stops(of: next.days[index]).filter { $0.id != stopID })
    return next
  }

  /// The trip with a stop put into a day: after `afterStopID` when the day
  /// has it, else at the end.
  static func adding(_ stop: Loci_Trip_TripStop, dayID: String, afterStopID: String?, to trip: Loci_Trip_TripDraft) -> Loci_Trip_TripDraft {
    guard let index = trip.days.firstIndex(where: { $0.id == dayID }) else { return trip }
    var next = trip
    var current = stops(of: next.days[index])
    let after = afterStopID.flatMap { id in current.firstIndex { $0.id == id } }
    current.insert(stop, at: after.map { $0 + 1 } ?? current.count)
    next.days[index].stops = renumbered(current)
    return next
  }

  /// Whether a stop keeps its place when an order is suggested. Nil when no
  /// day has the stop.
  static func isLocked(_ stopID: String, in trip: Loci_Trip_TripDraft) -> Bool? {
    trip.days.lazy.flatMap(\.stops).first { $0.id == stopID }?.locked
  }

  /// The trip with one stop locked or unlocked. Unchanged when no day has it.
  static func settingLocked(_ locked: Bool, stopID: String, in trip: Loci_Trip_TripDraft) -> Loci_Trip_TripDraft {
    guard let day = trip.days.firstIndex(where: { $0.stops.contains { $0.id == stopID } }),
      let index = trip.days[day].stops.firstIndex(where: { $0.id == stopID })
    else { return trip }
    var next = trip
    next.days[day].stops[index].locked = locked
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

  /// Where a stop dragged among the open stops lands in the whole day: the
  /// index for `dropping`, counted with the stop lifted out. Done and skipped
  /// stops are folded away on screen, so the drag only says where the stop
  /// goes among the open ones (`openIndex`, counted with it lifted out). It
  /// lands right after the open stop that now precedes it, or right before
  /// the first open stop when it leads; the folded stops keep their
  /// neighbours. Nil when nothing moves.
  static func indexAmongAll(dropping stopID: String, atOpenIndex openIndex: Int, open: [String], in ids: [String]) -> Int? {
    let wanted = dropping(stopID, at: openIndex, in: open)
    guard wanted != open, let place = wanted.firstIndex(of: stopID) else { return nil }
    let rest = ids.filter { $0 != stopID }
    if place > 0 { return rest.firstIndex(of: wanted[place - 1]).map { $0 + 1 } }
    return wanted.count > 1 ? rest.firstIndex(of: wanted[1]) : nil
  }

  private static func renumbered(_ stops: [Loci_Trip_TripStop]) -> [Loci_Trip_TripStop] {
    stops.enumerated().map { index, stop in
      var stop = stop
      stop.orderIndex = Int32(index)
      return stop
    }
  }
}
