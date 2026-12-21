import CoreLocation
import Foundation
import LociConnectProto

/// "Pick up where you left off": the open and skipped stops of one city, the
/// city choice and the order. Pure: the trip goes in, plain data comes out.
/// The web's `liveday/leftovers.ts` is the reference.
nonisolated struct LeftoverStop: Equatable, Sendable {
  var id: String
  /// The stop's own day, the one ticks are sent against.
  var dayID: String
  /// `""` is a real key: a day with no city name.
  var cityKey: String
  var cityName: String
  var isSkipped: Bool
  /// Nil: nowhere to walk to.
  var latitude: Double?
  var longitude: Double?

  var coordinate: CLLocationCoordinate2D? {
    guard let latitude, let longitude else { return nil }
    return CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
  }
}

nonisolated struct LeftoverCity: Equatable, Sendable, Identifiable {
  var key: String
  var name: String
  var count: Int
  var id: String { key }
}

nonisolated struct LeftoverOrderPlan: Equatable, Sendable {
  /// Nil: fewer than two placed stops.
  var request: Loci_Trip_SuggestStopOrderRequest?
  /// Every leftover of the city, in trip order.
  var tripOrder: [String]
}

nonisolated struct LeftoverEnd: Equatable, Sendable {
  var title: String
  var next: LeftoverCity?
}

nonisolated enum Leftovers {
  /// A fix farther than this from every leftover says nothing about the city.
  static let cityRadiusKm = 30.0
  static let dayPrefix = "left:"

  static func dayID(_ cityKey: String) -> String { dayPrefix + cityKey }

  static func cityKey(fromDayID id: String) -> String? {
    id.hasPrefix(dayPrefix) ? String(id.dropFirst(dayPrefix.count)) : nil
  }

  /// Lower case, no marks, every run of anything but `a-z0-9` one space.
  static func key(_ cityName: String) -> String {
    let folded = cityName.decomposedStringWithCanonicalMapping.unicodeScalars
      .filter { !$0.properties.isDiacritic && $0.properties.generalCategory != .nonspacingMark }
    var out = ""
    var gap = false
    for scalar in String(String.UnicodeScalarView(folded)).lowercased().unicodeScalars {
      let isWord = (scalar >= "a" && scalar <= "z") || (scalar >= "0" && scalar <= "9")
      if isWord {
        if gap, !out.isEmpty { out.append(" ") }
        gap = false
        out.unicodeScalars.append(scalar)
      } else {
        gap = true
      }
    }
    return out
  }

  /// Open and skipped stops, in trip order: day number, then the day's order.
  /// `statusOf` is a status shown for a stop, which wins over the server's.
  static func stops(in trip: Loci_Trip_TripDraft, statusOf: (String) -> LiveStopStatus? = { _ in nil }) -> [LeftoverStop] {
    var out: [LeftoverStop] = []
    let days = trip.days.enumerated().sorted { a, b in
      a.element.dayNumber == b.element.dayNumber ? a.offset < b.offset : a.element.dayNumber < b.element.dayNumber
    }.map(\.element)
    for day in days {
      let name = day.cityName.isEmpty ? trip.cityName : day.cityName
      let display = name.isEmpty ? trip.title : name
      for stop in TripOrder.stops(of: day) {
        let status = statusOf(stop.id) ?? LiveStopStatus(stop.status)
        if status == .done { continue }
        let coordinate = DayTimeline.coordinate(of: stop)
        out.append(
          LeftoverStop(
            id: stop.id,
            dayID: day.id,
            cityKey: key(name),
            cityName: display,
            isSkipped: status == .skipped,
            latitude: coordinate?.latitude,
            longitude: coordinate?.longitude
          )
        )
      }
    }
    return out
  }

  /// Cities that still have leftovers, in trip order.
  static func cities(_ left: [LeftoverStop]) -> [LeftoverCity] {
    var out: [LeftoverCity] = []
    for stop in left {
      if let index = out.firstIndex(where: { $0.key == stop.cityKey }) {
        out[index].count += 1
      } else {
        out.append(LeftoverCity(key: stop.cityKey, name: stop.cityName, count: 1))
      }
    }
    return out
  }

  /// The city to walk: the one asked for when it has leftovers, else the city
  /// of the leftover nearest the fix when within the radius, else the first.
  static func chooseCity(_ left: [LeftoverStop], asked: String?, fix: CLLocationCoordinate2D?) -> String? {
    guard let first = left.first else { return nil }
    if let asked, left.contains(where: { $0.cityKey == asked }) { return asked }
    if let fix {
      let here = CLLocation(latitude: fix.latitude, longitude: fix.longitude)
      var best: (km: Double, key: String)?
      for stop in left {
        guard let c = stop.coordinate else { continue }
        let km = here.distance(from: CLLocation(latitude: c.latitude, longitude: c.longitude)) / 1000
        if best == nil || km < best?.km ?? .infinity { best = (km, stop.cityKey) }
      }
      if let best, best.km <= cityRadiusKm { return best.key }
    }
    return first.cityKey
  }

  /// The city's skipped stops: the ones this walk offers again.
  static func comeBackIDs(_ left: [LeftoverStop], cityKey: String) -> Set<String> {
    Set(left.filter { $0.cityKey == cityKey && $0.isSkipped }.map(\.id))
  }

  static func orderPlan(_ left: [LeftoverStop], cityKey: String, origin: CLLocationCoordinate2D?) -> LeftoverOrderPlan {
    let city = left.filter { $0.cityKey == cityKey }
    let tripOrder = city.map(\.id)
    var placed = city.filter { $0.coordinate != nil }
    guard placed.count >= 2 else { return LeftoverOrderPlan(request: nil, tripOrder: tripOrder) }
    if placed.count > StopOrder.maxPoints {
      if let origin {
        let here = CLLocation(latitude: origin.latitude, longitude: origin.longitude)
        let metres = { (s: LeftoverStop) -> Double in
          here.distance(from: CLLocation(latitude: s.latitude ?? 0, longitude: s.longitude ?? 0))
        }
        let keep = Set(placed.sorted { metres($0) < metres($1) }.prefix(StopOrder.maxPoints).map(\.id))
        placed = placed.filter { keep.contains($0.id) }
      } else {
        placed = Array(placed.prefix(StopOrder.maxPoints))
      }
    }
    var request = Loci_Trip_SuggestStopOrderRequest()
    request.points = placed.map { stop in
      var point = Loci_Trip_RoutePoint()
      point.id = stop.id
      point.position = position(stop.latitude ?? 0, stop.longitude ?? 0)
      point.fixed = false
      return point
    }
    if let origin { request.origin = position(origin.latitude, origin.longitude) }
    return LeftoverOrderPlan(request: request, tripOrder: tripOrder)
  }

  /// The order to walk. An answer counts only when it holds exactly the stops
  /// asked about, once each; the stops not asked about follow in trip order.
  static func order(_ plan: LeftoverOrderPlan, answer: [String]?) -> [String] {
    guard let asked = plan.request?.points.map(\.id), let answer,
      answer.count == asked.count, Set(answer).count == answer.count, Set(answer) == Set(asked)
    else { return plan.tripOrder }
    let led = Set(answer)
    return answer + plan.tripOrder.filter { !led.contains($0) }
  }

  /// What a stop shows in the walk: one skipped earlier is offered again as
  /// open, until "Not now" puts it away. Done stays done.
  static func shown(_ status: LiveStopStatus, isComeBack: Bool, isNotNow: Bool) -> LiveStopStatus {
    status == .skipped && isComeBack && !isNotNow ? .open : status
  }

  /// The close of a city's walk. The Walk ends with stops left open, so it is
  /// decided once the walk is over, and not for no stops at all.
  static func end(cityName: String, statuses: [LiveStopStatus], others: [LeftoverCity], walkIsOver: Bool) -> LeftoverEnd? {
    guard walkIsOver, !statuses.isEmpty else { return nil }
    let title = statuses.allSatisfy { $0 == .done } ? TripProgressCopy.allSeen(cityName) : TripProgressCopy.doneForNow(cityName)
    return LeftoverEnd(title: title, next: others.first)
  }

  private static func position(_ latitude: Double, _ longitude: Double) -> Loci_Trip_RoutePosition {
    var position = Loci_Trip_RoutePosition()
    position.latitude = latitude
    position.longitude = longitude
    return position
  }
}
