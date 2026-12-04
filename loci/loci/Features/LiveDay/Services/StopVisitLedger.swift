import CoreLocation
import Foundation
import LociConnectProto

/// The visits to a trip's stops that the traveller's history already holds,
/// or is being told of, so that ticking a stop and walking up to it are one
/// visit.
///
/// A server that knows `visit_recorded` files the visit with the tick; the app
/// then sends no RecordVisit for that stop, whether because of the tick or of
/// a walk that arrives there later. On an older server the app sends it, once.
/// Kept on the phone, because a tick may be answered days after the walk.
nonisolated struct StopVisitLedger: @unchecked Sendable {
  static let key = "loci_stop_visits"
  /// Longer than a tick is kept (`StopMarkOutbox.keep`).
  static let keep: TimeInterval = 8 * 24 * 3600
  private static let byServer = "|server"

  var defaults: UserDefaults = .standard

  /// True for whoever asks first about this stop on this day: they record the visit.
  func claim(_ visit: SpotVisit, accountID: String, on date: Date, now: Date = Date()) -> Bool {
    guard let key = Self.key(visit, accountID: accountID, on: date) else { return true }
    var held = all(now: now)
    guard held[key] == nil, held[key + Self.byServer] == nil else { return false }
    held[key] = now
    defaults.set(held, forKey: Self.key)
    return true
  }

  /// Recording it failed: the next chance may try again.
  func release(_ visit: SpotVisit, accountID: String, on date: Date, now: Date = Date()) {
    guard let key = Self.key(visit, accountID: accountID, on: date) else { return }
    var held = all(now: now)
    held[key] = nil
    defaults.set(held, forKey: Self.key)
  }

  /// The server filed the visit itself, with the tick.
  func hold(_ visit: SpotVisit, accountID: String, on date: Date, now: Date = Date()) {
    guard let key = Self.key(visit, accountID: accountID, on: date) else { return }
    var held = all(now: now)
    held[key + Self.byServer] = now
    defaults.set(held, forKey: Self.key)
  }

  /// The stop is no longer done, so the server took back the visit it had
  /// filed. One the app recorded stays: no server takes that back.
  func reopened(_ visit: SpotVisit, accountID: String, now: Date = Date()) {
    guard let stop = Self.stop(visit, accountID: accountID) else { return }
    let held = all(now: now)
    defaults.set(held.filter { !($0.key.hasPrefix(stop) && $0.key.hasSuffix(Self.byServer)) }, forKey: Self.key)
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

/// What a tick the server took means for the traveller's history.
nonisolated enum StopVisitRule: Equatable {
  /// The server filed the visit: RecordVisit must not be sent for it.
  case held
  /// An older server, which files no visit with a tick. The app sends
  /// RecordVisit, as for an arrival, when the phone was at the stop.
  case record(CLLocation)
  /// Ticked from somewhere else on an older server: no visit, as before.
  case elsewhere
  /// No longer done: the visit a server filed with the tick is gone.
  case reopened

  /// How near, and how sure of it, the phone must have been: what the server
  /// asks before it scores a visit (MaxVisitDistanceM, MaxVisitAccuracyM).
  static let nearby: CLLocationDistance = 150
  static let accuracy: CLLocationAccuracy = 100

  init(_ mark: StopMark, visit: SpotVisit, recorded: Bool) {
    guard mark.status == .done else {
      self = .reopened
      return
    }
    guard !recorded else {
      self = .held
      return
    }
    let place = CLLocation(latitude: visit.latitude, longitude: visit.longitude)
    if let fix = mark.fix, fix.accuracy <= Self.accuracy, fix.location.distance(from: place) <= Self.nearby {
      self = .record(fix.location)
    } else {
      self = .elsewhere
    }
  }
}
