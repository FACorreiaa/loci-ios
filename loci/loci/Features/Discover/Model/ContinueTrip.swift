import Foundation
import LociConnectProto
import SwiftProtobuf

/// Home's fallback trip band when no trip covers today: the next upcoming kept
/// trip, else the latest kept one. Own trips only; a draft or a trip from an
/// old server (no `savedAt`) never counts as kept.
nonisolated struct ContinueTrip: Equatable, Sendable {
  enum Kind: Sendable { case upcoming, latestKept }

  let trip: Loci_Trip_TripDraft
  let kind: Kind

  static func pick(trips: [Loci_Trip_TripDraft], now: Date = Date(), calendar: Calendar = .current) -> ContinueTrip? {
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
    guard let latest = kept.max(by: { $0.savedAt.date < $1.savedAt.date }) else { return nil }
    return ContinueTrip(trip: latest, kind: .latestKept)
  }
}
