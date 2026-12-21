import Foundation
import LociConnectProto
import SwiftProtobuf

/// Home's fallback trip band when no trip covers today: the next upcoming kept
/// trip, else (with trip progress on) the unfinished one walked last, else the
/// latest kept one. Own trips only; a draft or a trip from an old server (no
/// `savedAt`) never counts as kept.
nonisolated struct ContinueTrip: Equatable, Sendable {
  enum Kind: Sendable { case upcoming, pickUp, latestKept }

  let trip: Loci_Trip_TripDraft
  let kind: Kind

  /// Stops not yet seen: open or skipped.
  var left: Int { TripProgress(trip).left }

  static func pick(
    trips: [Loci_Trip_TripDraft], now: Date = Date(), calendar: Calendar = .current, progress: Bool = false
  ) -> ContinueTrip? {
    let kept = trips.filter { $0.hasSavedAt && !$0.hasOwner }
    let today = calendar.startOfDay(for: now)
    let upcoming =
      kept
      .compactMap { trip -> (Loci_Trip_TripDraft, Date)? in
        guard let start = trip.days.compactMap({ DayTimeline.localMidnight(of: $0, calendar: calendar) }).min(), start > today else { return nil }
        return (trip, start)
      }
      .min { $0.1 < $1.1 }
    if let upcoming { return ContinueTrip(trip: upcoming.0, kind: .upcoming) }
    if progress, let walked = lastWalkedUnfinished(kept) { return ContinueTrip(trip: walked, kind: .pickUp) }
    guard let latest = kept.max(by: { $0.savedAt.date < $1.savedAt.date }) else { return nil }
    return ContinueTrip(trip: latest, kind: .latestKept)
  }

  /// The unfinished trip with stops left that was walked last (a tick from
  /// history is not a walk); the same moment goes to the one updated last.
  private static func lastWalkedUnfinished(_ kept: [Loci_Trip_TripDraft]) -> Loci_Trip_TripDraft? {
    kept
      .filter { !$0.hasFinishedAt }
      .compactMap { trip -> (trip: Loci_Trip_TripDraft, walkedAt: Date)? in
        let progress = TripProgress(trip)
        guard progress.walked > 0, progress.left > 0 else { return nil }
        return (trip, progress.lastWalkedAt ?? .distantPast)
      }
      .max { ($0.walkedAt, $0.trip.updatedAt.date) < ($1.walkedAt, $1.trip.updatedAt.date) }?
      .trip
  }
}
