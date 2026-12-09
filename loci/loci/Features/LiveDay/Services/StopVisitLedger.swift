import Foundation

/// The trip stops whose visit the server filed with their tick, so that a
/// walk or an arrival fence reaching one later sends no RecordVisit as well.
///
/// A server that knows `visit_recorded` files the visit when a stop is marked
/// done and says so. A server from before that files none and says false:
/// nothing is held, and arrivals send RecordVisit as they always have. Kept on
/// the phone, because a tick kept offline may be answered after the app
/// started anew, and the walk may reach the stop after that.
nonisolated struct StopVisitLedger: @unchecked Sendable {
  static let key = "loci_stop_visits"
  /// Longer than a tick is kept (`StopMarkOutbox.keep`).
  static let keep: TimeInterval = 8 * 24 * 3600

  var defaults: UserDefaults = .standard

  /// The server holds this visit: RecordVisit must not be sent for it.
  func isHeld(_ visit: SpotVisit, accountID: String, on date: Date, now: Date = Date()) -> Bool {
    guard let key = Self.key(visit, accountID: accountID, on: date) else { return false }
    return all(now: now)[key] != nil
  }

  /// The server filed the visit itself, with the tick.
  func hold(_ visit: SpotVisit, accountID: String, on date: Date, now: Date = Date()) {
    guard let key = Self.key(visit, accountID: accountID, on: date) else { return }
    var held = all(now: now)
    held[key] = now
    defaults.set(held, forKey: Self.key)
  }

  /// The stop is no longer done, so the server took back the visit it had
  /// filed, on whichever day that was.
  func reopened(_ visit: SpotVisit, accountID: String, now: Date = Date()) {
    guard let stop = Self.stop(visit, accountID: accountID) else { return }
    defaults.set(all(now: now).filter { !$0.key.hasPrefix(stop) }, forKey: Self.key)
  }

  private func all(now: Date) -> [String: Date] {
    let stored = defaults.dictionary(forKey: Self.key) as? [String: Date] ?? [:]
    return stored.filter { now.timeIntervalSince($0.value) < Self.keep }
  }

  /// The same place, on the same trip, on the same local day, which is what
  /// the server calls the same visit. Nil outside a trip: nothing ticks those.
  private static func key(_ visit: SpotVisit, accountID: String, on date: Date) -> String? {
    stop(visit, accountID: accountID).map { $0 + ProgressReporter.dayKey(date) }
  }

  private static func stop(_ visit: SpotVisit, accountID: String) -> String? {
    guard let tripID = visit.tripID, !tripID.isEmpty else { return nil }
    let place = visit.poiID.isEmpty ? String(format: "%.4f,%.4f", visit.latitude, visit.longitude) : visit.poiID
    return [accountID, tripID, place, ""].joined(separator: "|")
  }
}
