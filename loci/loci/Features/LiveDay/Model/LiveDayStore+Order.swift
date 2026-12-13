import Foundation
import LociConnectProto

/// Lock, Best order and a point held on the map: the day's order as the
/// traveller shapes it beyond dragging.
extension LiveDayStore {
  /// A point picked on the map, added to the end of the day under the name
  /// the traveller gave it. It has no place behind it: the pin is the stop.
  func addPoint(name: String, latitude: Double, longitude: Double) {
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    var stop = Loci_Trip_TripStop()
    stop.name = trimmed.isEmpty ? Self.pointName : String(trimmed.prefix(300))
    stop.latitude = latitude
    stop.longitude = longitude
    add(stop)
  }

  static let pointName = String(localized: "Pinned point")

  /// Locks and suggested orders are offered: the owner, online, on a server
  /// that has them.
  var canLock: Bool { canReorder && capability.isSupported }

  /// Keeps a stop in its place when an order is suggested, or lets it go.
  /// The traveller can still drag it.
  func setLocked(_ stopID: String, _ locked: Bool) {
    guard canLock else { return }
    queue.lock(stopID: stopID, locked: locked)
  }

  /// What Best order would ask for the day as it is now.
  private var orderRequest: Loci_Trip_SuggestStopOrderRequest? { StopOrder.request(stops: stops, origin: origin) }

  /// Best order is offered: nothing waiting to be saved, and at least two
  /// stops free to move.
  var canSuggestOrder: Bool { canLock && !queue.hasUnsaved && orderRequest != nil }

  /// The suggested order, while it still fits the day: any change to the
  /// order, a tick, a lock or the start makes it stale, and it is dropped.
  var suggestion: OrderSuggestion? {
    guard let held = heldSuggestion, held.dayID == dayID, !queue.hasUnsaved, held.request == orderRequest else { return nil }
    return held
  }

  static let noBetterOrderNotice = String(localized: "This order is already about as short as it gets.")
  static let suggestFailedNotice = String(localized: "Couldn't find a better order. Try again.")

  /// Asks the server for a shorter order. It changes nothing: the traveller
  /// sees the saving first and takes it with `acceptSuggestion`.
  func suggestOrder() async {
    guard canSuggestOrder, !isSuggesting, let request = orderRequest else { return }
    let day = dayID
    isSuggesting = true
    heldSuggestion = nil
    defer { isSuggesting = false }
    do {
      let response = try await orders.suggest(request)
      // The day changed while the server was thinking: that answer is for another day.
      guard day == dayID, request == orderRequest else { return }
      if let suggestion = OrderSuggestion(dayID: day, request: request, response: response) {
        heldSuggestion = suggestion
      } else {
        say(Self.noBetterOrderNotice)
      }
    } catch {
      if error.isUnimplemented { capability.noteUnimplemented() }
      if !error.isCancelled { say(Self.suggestFailedNotice) }
    }
  }

  /// Takes the suggested order: one reorder, saved like a drag.
  func acceptSuggestion() {
    guard canReorder, let suggestion else { return }
    heldSuggestion = nil
    queue.reorder(dayID: suggestion.dayID, wanted: suggestion.order)
    scheduleRoute()
  }

  func dismissSuggestion() { heldSuggestion = nil }
}
