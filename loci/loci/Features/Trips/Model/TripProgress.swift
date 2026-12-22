import Foundation
import LociConnectProto
import SwiftProtobuf

/// How far along a trip is, counted from its stops' marks (web:
/// lib/trips/progress.ts holds the rules this follows).
nonisolated struct TripProgress: Equatable, Sendable {
  var total = 0
  /// Done stops.
  var seen = 0
  var open = 0
  var skipped = 0
  /// Done stops that were walked: not ticked from history.
  var walked = 0
  /// Latest `statusAt` among done stops that are not `fromHistory`.
  var lastWalkedAt: Date?
  /// A finish, at least one stop and every stop done.
  var everyStop = false
  /// Latest `statusAt` of any stop, when `everyStop`.
  var everyStopAt: Date?

  var left: Int { open + skipped }

  /// `statusOf` is the shown tick for a stop (an unsent or just-answered one);
  /// nil means the trip's own.
  init(_ trip: Loci_Trip_TripDraft, statusOf: (String) -> LiveStopStatus? = { _ in nil }) {
    var lastAny: Date?
    for stop in trip.days.flatMap(\.stops) {
      total += 1
      let status = statusOf(stop.id) ?? LiveStopStatus(stop.status)
      let at = stop.hasStatusAt ? stop.statusAt.date : nil
      lastAny = Self.later(lastAny, at)
      switch status {
      case .done:
        seen += 1
        if !stop.fromHistory {
          walked += 1
          lastWalkedAt = Self.later(lastWalkedAt, at)
        }
      case .skipped: skipped += 1
      case .open: open += 1
      }
    }
    everyStop = trip.hasFinishedAt && total > 0 && seen == total
    everyStopAt = everyStop ? lastAny : nil
  }

  private static func later(_ lhs: Date?, _ rhs: Date?) -> Date? {
    guard let lhs else { return rhs }
    guard let rhs else { return lhs }
    return max(lhs, rhs)
  }

  /// Days to stamp: nothing is open, the trip is not finished and the day has
  /// stops and no `completedAt`. Reads the server's marks only.
  static func unstampedDays(_ trip: Loci_Trip_TripDraft) -> [String] {
    guard !trip.hasFinishedAt else { return [] }
    let stops = trip.days.flatMap(\.stops)
    guard !stops.isEmpty, !stops.contains(where: { LiveStopStatus($0.status) == .open }) else { return [] }
    return trip.days.filter { !$0.stops.isEmpty && !$0.hasCompletedAt }.map(\.id)
  }

  /// Whether marking these stops done would finish the trip, by the server's
  /// rule: every day with stops is stamped, or has nothing open and at least one done.
  static func isFinished(
    _ trip: Loci_Trip_TripDraft, byMarking stopIDs: [String], statusOf: (String) -> LiveStopStatus?
  ) -> Bool {
    guard !trip.hasFinishedAt else { return false }
    let days = trip.days.filter { !$0.stops.isEmpty }
    return !days.isEmpty
      && days.allSatisfy { day in
        guard !day.hasCompletedAt else { return true }
        let statuses = day.stops.map {
          stopIDs.contains($0.id) ? .done : statusOf($0.id) ?? LiveStopStatus($0.status)
        }
        return statuses.contains(.done) && !statuses.contains(.open)
      }
  }

  static func dayID(ofStop stopID: String, in trip: Loci_Trip_TripDraft) -> String? {
    trip.days.first { $0.stops.contains { $0.id == stopID } }?.id
  }
}
