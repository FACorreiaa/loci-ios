import CoreLocation
import Foundation
import LociConnectProto

/// Asking the server for a shorter order of a day's stops (web:
/// lib/liveday/best-order.ts). Pure.
///
/// The whole day is sent, in its order, so the answer is an order for the
/// whole day. Only open stops that are somewhere and free to move are moved:
/// - a locked stop, or one planned for a set time, keeps its place and still
///   counts towards the distance;
/// - a done or skipped stop, one with no position, and the stop the route
///   starts at keep their place and add nothing, as the route passes them by.
nonisolated enum StopOrder {
  /// The most points the server puts in order.
  static let maxPoints = 25

  /// What to send for the day, or nil when there is nothing to put in order:
  /// fewer than two stops free to move, or more stops than the server takes.
  static func request(stops: [LiveStop], origin: ResolvedOrigin?) -> Loci_Trip_SuggestStopOrderRequest? {
    guard (2...maxPoints).contains(stops.count), !stops.contains(where: { ReorderQueue.isBeingAdded($0.id) }) else { return nil }
    var request = Loci_Trip_SuggestStopOrderRequest()
    request.points = stops.map { point(for: $0, startID: origin?.stopID) }
    guard request.points.filter({ $0.hasPosition && !$0.fixed }).count >= 2 else { return nil }
    if let origin { request.origin = position(latitude: origin.latitude, longitude: origin.longitude) }
    return request
  }

  /// Whether a stop keeps its place: locked, or planned for a set time. Done,
  /// skipped and unplaced stops keep theirs too (see `point`).
  static func isFixed(_ stop: LiveStop) -> Bool { stop.isLocked || stop.stop.hasStartMinute }

  private static func point(for stop: LiveStop, startID: String?) -> Loci_Trip_RoutePoint {
    var point = Loci_Trip_RoutePoint()
    point.id = stop.id
    guard stop.isOnRoute, stop.id != startID, let coordinate = stop.coordinate else {
      // Passed by: it keeps its place and adds no distance.
      point.fixed = true
      return point
    }
    point.position = position(latitude: coordinate.latitude, longitude: coordinate.longitude)
    point.fixed = isFixed(stop)
    return point
  }

  private static func position(latitude: Double, longitude: Double) -> Loci_Trip_RoutePosition {
    var position = Loci_Trip_RoutePosition()
    position.latitude = latitude
    position.longitude = longitude
    return position
  }
}

/// A shorter order the server suggested, and what it was asked, so it can be
/// told apart from a day that has changed since.
nonisolated struct OrderSuggestion: Equatable, Sendable {
  let dayID: String
  let request: Loci_Trip_SuggestStopOrderRequest
  /// Every stop of the day, in the suggested order.
  let order: [String]
  /// Straight-line metres in the order sent, and as suggested.
  let beforeMeters: Double
  let afterMeters: Double

  /// How much shorter, in straight-line metres.
  var savedMeters: Double { max(beforeMeters - afterMeters, 0) }

  /// The server's answer to `request`. Nil when it changes nothing: the server
  /// sends the order back as it was when no order is worth suggesting.
  init?(dayID: String, request: Loci_Trip_SuggestStopOrderRequest, response: Loci_Trip_SuggestStopOrderResponse) {
    let sent = request.points.map(\.id)
    guard response.orderedIds != sent, response.orderedIds.count == sent.count, Set(response.orderedIds) == Set(sent) else { return nil }
    self.dayID = dayID
    self.request = request
    order = response.orderedIds
    beforeMeters = response.beforeMeters
    afterMeters = response.afterMeters
  }
}
