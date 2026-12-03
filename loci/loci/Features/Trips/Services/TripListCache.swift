import Foundation
import LociConnectProto

/// Cache ids for the `.trips` kind. "all" is the unfiltered list with shared
/// trips: Home's Today band, prefetch, visit logging and taste fences read it,
/// so only that exact request may write it. Every other filter has its own id.
nonisolated enum TripListCache {
  static func id(_ filter: Loci_Trip_TripListFilter, includeMember: Bool) -> String {
    switch filter {
    case .kept: includeMember ? "kept" : "kept-own"
    case .drafts: includeMember ? "drafts" : "drafts-own"
    case .deleted: "deleted"
    default: includeMember ? "all" : "all-own"
    }
  }

  /// Stores a list under the id of the request that produced it.
  static func store(_ trips: [Loci_Trip_TripDraft], filter: Loci_Trip_TripListFilter, includeMember: Bool, cache: LocalCache = .shared) async throws {
    var response = Loci_Trip_ListTripsResponse()
    response.trips = trips
    try await cache.put(response, kind: .trips, id: id(filter, includeMember: includeMember))
  }

  /// Drops a trip from every cached list and its detail, so a deleted trip does
  /// not come back from a cached list while offline.
  static func evict(tripID: String, cache: LocalCache = .shared) async {
    for listID in await cache.ids(kind: .trips) {
      guard let cached = await cache.get(Loci_Trip_ListTripsResponse.self, kind: .trips, id: listID) else { continue }
      var response = cached.value
      response.trips.removeAll { $0.id == tripID }
      guard response.trips.count != cached.value.trips.count else { continue }
      try? await cache.put(response, kind: .trips, id: listID)
    }
    await cache.remove(kind: .trip, id: tripID)
  }

  /// An edit can auto-keep a draft, which changes the filtered lists but not
  /// "all". Removes every cached list except "all".
  static func invalidateFiltered(cache: LocalCache = .shared) async {
    for listID in await cache.ids(kind: .trips) where listID != "all" { await cache.remove(kind: .trips, id: listID) }
  }

  /// Fetches the unfiltered list with shared trips and writes "all". Every
  /// mutation calls it before bumping `TripListChanges`, so a reader sees the
  /// new list; Home calls it on load. Offline it leaves the copy as it was.
  @MainActor static func refreshAll(using client: TripTrackingClient, cache: LocalCache = .shared) async {
    guard let all = try? await client.list(.unspecified, true) else { return }
    try? await store(all, filter: .unspecified, includeMember: true, cache: cache)
  }
}
