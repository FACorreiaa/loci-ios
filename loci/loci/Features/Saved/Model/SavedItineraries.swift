import Foundation
import LociConnectProto
import Observation

/// Which saved bookmarks are still "older saves": the ones no trip stands in for.
/// A bookmark and the trip made from it are the same itinerary, so the trip wins.
nonisolated enum SavedItineraries {
  /// Bookmarks that match no kept, deleted or draft trip.
  ///
  /// - Rule 1: the bookmark id is a trip id.
  /// - Rule 2: the bookmark's session is the trip's source session or one of its cities' sessions.
  /// - Rule 4: the bookmark has no session and its normalised title equals a kept or deleted trip's.
  ///
  /// Drafts hide a bookmark by rules 1 and 2 only: a pre-tracking bookmark that merely
  /// shares a draft's title stays visible. Rule 3 is web-only.
  static func older(
    bookmarks: [Loci_Itinerary_UserSavedItinerary],
    kept: [Loci_Trip_TripDraft],
    deleted: [Loci_Trip_TripDraft],
    drafts: [Loci_Trip_TripDraft] = []
  ) -> [Loci_Itinerary_UserSavedItinerary] {
    let titled = kept + deleted
    let known = titled + drafts
    let ids = Set(known.map(\.id))
    var sessions = Set<String>()
    for trip in known {
      if trip.hasSourceSessionID, !trip.sourceSessionID.isEmpty { sessions.insert(trip.sourceSessionID) }
      for city in trip.cities where !city.sessionID.isEmpty { sessions.insert(city.sessionID) }
    }
    let titles = Set(titled.map { normalised($0.title) }.filter { !$0.isEmpty })
    return bookmarks.filter { bookmark in
      if ids.contains(bookmark.id) { return false }
      let hasSession = bookmark.hasSessionID && !bookmark.sessionID.isEmpty
      if hasSession { return !sessions.contains(bookmark.sessionID) }
      return !titles.contains(normalised(bookmark.title))
    }
  }

  /// Lowercased, trimmed, runs of whitespace collapsed to one space.
  static func normalised(_ title: String) -> String {
    title.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
  }
}

/// The trips behind Saved › Itineraries: own kept trips, plus own deleted and
/// draft trips so their twin bookmarks stay hidden. Only on a server with trip
/// tracking; otherwise (or after it flips back to old) it contributes nothing
/// and Saved shows today's bookmark list.
@MainActor @Observable
final class SavedTripsModel {
  private(set) var kept: [Loci_Trip_TripDraft] = []
  private var deleted: [Loci_Trip_TripDraft] = []
  private var drafts: [Loci_Trip_TripDraft] = []
  /// The kept list failed with no copy on the phone: Saved says so rather than
  /// "No saved itineraries". Nil on success, and when the server turned out old.
  private(set) var failure: String?

  /// Bumped by every `load()`: only the latest load may assign, so a slow
  /// older response cannot bring back a trip a newer load already dropped.
  private var generation = 0

  private let client: TripTrackingClient
  private let tracking: TripTrackingStore
  private let cache: LocalCache

  init(client: TripTrackingClient, tracking: TripTrackingStore, cache: LocalCache = .shared) {
    self.client = client
    self.tracking = tracking
    self.cache = cache
  }

  var showsTrips: Bool { tracking.support == .new }

  /// Changes when the lists must be loaded again: the probe finishing or flipping.
  var loadKey: String { "\(tracking.support)" }

  /// Kept trips to list; none unless the server has trip tracking.
  var keptTrips: [Loci_Trip_TripDraft] { showsTrips ? kept : [] }

  /// The bookmarks to list below the kept trips; every bookmark when the server
  /// has no trip tracking, so Saved is never emptied by a flip back to old.
  func older(_ bookmarks: [Loci_Itinerary_UserSavedItinerary]) -> [Loci_Itinerary_UserSavedItinerary] {
    guard showsTrips else { return bookmarks }
    return SavedItineraries.older(bookmarks: bookmarks, kept: kept, deleted: deleted, drafts: drafts)
  }

  /// The phone's copies first, then the server. Probes first while the
  /// support is still unknown, so the first visit does not wait for launch's probe.
  func load() async {
    if tracking.support == .unknown { await tracking.refresh() }
    guard showsTrips else {
      failure = nil
      return
    }
    generation += 1
    let token = generation
    async let keptList = loadList(.kept, token: token) { [weak self] in self?.kept = $0 }
    async let deletedList = loadList(.deleted, token: token) { [weak self] in self?.deleted = $0 }
    async let draftList = loadList(.drafts, token: token) { [weak self] in self?.drafts = $0 }
    let (keptResult, deletedResult, draftResult) = await (keptList, deletedList, draftList)
    guard !Task.isCancelled, token == generation else { return }
    if let trips = keptResult.value?.trips { kept = trips }
    if let trips = deletedResult.value?.trips { deleted = trips }
    if let trips = draftResult.value?.trips { drafts = trips }
    // An Unimplemented answer flipped the support to old: bookmarks show, no error.
    if case .missing(let reason) = keptResult, showsTrips {
      failure = reason.userMessage
    } else {
      failure = nil
    }
  }

  /// A failed list with no copy leaves the previous rows alone; an old server
  /// flips the support, which hides them all.
  private func loadList(
    _ filter: Loci_Trip_TripListFilter,
    token: Int,
    onCached: @escaping @MainActor ([Loci_Trip_TripDraft]) -> Void
  ) async -> Loaded<Loci_Trip_ListTripsResponse> {
    let client = client
    let result = await cacheThrough(
      Loci_Trip_ListTripsResponse.self,
      kind: .trips,
      id: TripListCache.id(filter, includeMember: false),
      cache: cache,
      onCached: { [weak self] copy in
        guard !Task.isCancelled, self?.generation == token else { return }
        onCached(copy.value.trips)
      }
    ) {
      do {
        var response = Loci_Trip_ListTripsResponse()
        response.trips = try await client.list(filter, false)
        return response
      } catch let failure as TripRPCError {
        if failure.isUnimplemented { self.tracking.noteUnimplemented() }
        throw APIError.custom(failure.message)
      }
    }
    return result
  }
}
