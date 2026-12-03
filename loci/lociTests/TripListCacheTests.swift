import Foundation
import LociConnectProto
import Testing

@testable import loci

struct TripListCacheTests {
  private func temporaryCache() -> LocalCache {
    LocalCache(root: FileManager.default.temporaryDirectory.appending(path: "loci-cache-\(UUID().uuidString)"))
  }

  private func trip(_ id: String) -> Loci_Trip_TripDraft {
    var trip = Loci_Trip_TripDraft()
    trip.id = id
    return trip
  }

  private func list(_ ids: [String]) -> Loci_Trip_ListTripsResponse {
    var response = Loci_Trip_ListTripsResponse()
    response.trips = ids.map(trip)
    return response
  }

  @Test func cacheIDsAreDistinctPerFilter() {
    #expect(TripListCache.id(.unspecified, includeMember: true) == "all")
    #expect(TripListCache.id(.unspecified, includeMember: false) == "all-own")
    #expect(TripListCache.id(.kept, includeMember: true) == "kept")
    #expect(TripListCache.id(.kept, includeMember: false) == "kept-own")
    #expect(TripListCache.id(.drafts, includeMember: true) == "drafts")
    #expect(TripListCache.id(.drafts, includeMember: false) == "drafts-own")
    #expect(TripListCache.id(.deleted, includeMember: true) == "deleted")
    #expect(TripListCache.id(.deleted, includeMember: false) == "deleted")
  }

  @Test func filteredListNeverWritesAll() async throws {
    let cache = temporaryCache()
    // A kept, own-only list lands under its own id and leaves "all" untouched.
    try await TripListCache.store([trip("a")], filter: .kept, includeMember: false, cache: cache)
    #expect(await cache.ids(kind: .trips) == ["kept-own"])
    #expect(await cache.get(Loci_Trip_ListTripsResponse.self, kind: .trips, id: "all") == nil)
    try await TripListCache.store([trip("a")], filter: .unspecified, includeMember: true, cache: cache)
    #expect(await cache.ids(kind: .trips) == ["all", "kept-own"])
  }

  @Test func evictRemovesTripFromEveryListAndDetail() async throws {
    let cache = temporaryCache()
    try await cache.put(list(["a", "b"]), kind: .trips, id: "all")
    try await cache.put(list(["a"]), kind: .trips, id: "kept-own")
    try await cache.put(list(["b"]), kind: .trips, id: "drafts")
    try await cache.put(trip("a"), kind: .trip, id: "a")
    await TripListCache.evict(tripID: "a", cache: cache)
    #expect(await cache.get(Loci_Trip_ListTripsResponse.self, kind: .trips, id: "all")?.value.trips.map(\.id) == ["b"])
    #expect(await cache.get(Loci_Trip_ListTripsResponse.self, kind: .trips, id: "kept-own")?.value.trips.isEmpty == true)
    #expect(await cache.get(Loci_Trip_ListTripsResponse.self, kind: .trips, id: "drafts")?.value.trips.map(\.id) == ["b"])
    #expect(await cache.get(Loci_Trip_TripDraft.self, kind: .trip, id: "a") == nil)
  }

  @Test func invalidateFilteredKeepsAll() async throws {
    let cache = temporaryCache()
    try await cache.put(list(["a"]), kind: .trips, id: "all")
    try await cache.put(list(["a"]), kind: .trips, id: "kept")
    try await cache.put(list(["a"]), kind: .trips, id: "deleted")
    await TripListCache.invalidateFiltered(cache: cache)
    #expect(await cache.ids(kind: .trips) == ["all"])
  }
}
