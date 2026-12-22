import Foundation
import LociConnectProto

/// Home's trip band, from the "all" list: today's trip day, else the trip to
/// continue (`ContinueTrip`). Never both.
struct HomeTripBand {
  let today: TodayFirst?
  let continueTrip: ContinueTrip?

  init(trips: [Loci_Trip_TripDraft], now: Date = Date(), calendar: Calendar = .current, progress: Bool = false) {
    today = TodayFirst.pick(trips: trips, now: now, calendar: calendar)
    continueTrip = today == nil ? ContinueTrip.pick(trips: trips, now: now, calendar: calendar, progress: progress) : nil
  }

  /// From the phone's copy of "all", so a trip day still leads with no signal.
  static func cached(cache: LocalCache = .shared, now: Date = Date(), calendar: Calendar = .current) async -> HomeTripBand {
    let trips = await cache.get(Loci_Trip_ListTripsResponse.self, kind: .trips, id: "all")?.value.trips ?? []
    return HomeTripBand(trips: trips, now: now, calendar: calendar, progress: EntitlementsStore.shared.tripProgress)
  }

  /// The phone's copy first, then the server's. Home owns the freshness of
  /// "all": results-page edits, bookmarks, Compare, packs and shared copies
  /// never refresh it, and an install from before trip tracking has a copy
  /// with no `savedAt`. Offline the copy stays on screen.
  static func load(
    client: TripTrackingClient = .live,
    cache: LocalCache = .shared,
    now: Date = Date(),
    calendar: Calendar = .current,
    show: (HomeTripBand) -> Void
  ) async {
    show(await cached(cache: cache, now: now, calendar: calendar))
    await TripListCache.refreshAll(using: client, cache: cache)
    guard !Task.isCancelled else { return }
    show(await cached(cache: cache, now: now, calendar: calendar))
  }
}
