import Connect
import Foundation
import LociConnectProto
import SwiftProtobuf
import Testing

@testable import loci

@MainActor struct HomeTripBandTests {
  private nonisolated static func trip(_ id: String, kept: Bool) -> Loci_Trip_TripDraft {
    var trip = Loci_Trip_TripDraft()
    trip.id = id
    trip.cityName = "Lisbon"
    if kept { trip.savedAt.seconds = 1_790_000_000 }
    return trip
  }

  /// Serves "all" (or fails it, offline) and fails everything else.
  private func client(all: [Loci_Trip_TripDraft]?) -> TripTrackingClient {
    let unused = TripRPCError(code: nil, message: "unused")
    return TripTrackingClient(
      list: { filter, include throws(TripRPCError) in
        #expect(filter == .unspecified && include)
        guard let all else { throw TripRPCError(code: .unavailable, message: "offline") }
        return all
      },
      get: { _ throws(TripRPCError) in throw unused },
      setKept: { _, _ throws(TripRPCError) in throw unused },
      rename: { _, _, _ throws(TripRPCError) in throw unused },
      delete: { _ throws(TripRPCError) in throw unused },
      restoreDeleted: { _ throws(TripRPCError) in throw unused },
      addDay: { _, _, _ throws(TripRPCError) in throw unused },
      removeDay: { _, _, _ throws(TripRPCError) in throw unused },
      setStopNote: { _, _, _, _ throws(TripRPCError) in throw unused },
      versions: { _ throws(TripRPCError) in throw unused },
      restoreVersion: { _, _, _ throws(TripRPCError) in throw unused },
      copy: { _ throws(TripRPCError) in throw unused }
    )
  }

  private func cache(all: [Loci_Trip_TripDraft]) async throws -> LocalCache {
    let cache = LocalCache(root: FileManager.default.temporaryDirectory.appending(path: "loci-cache-\(UUID().uuidString)"))
    try await TripListCache.store(all, filter: .unspecified, includeMember: true, cache: cache)
    return cache
  }

  /// A copy of "all" from before trip tracking has no savedAt, so no row;
  /// the server's list has the kept trip, so the row follows it.
  @Test func staleAllWithoutSavedAtShowsTheKeptTripOnceRefreshed() async throws {
    let cache = try await cache(all: [Self.trip("k", kept: false)])
    var shown: [String?] = []
    await HomeTripBand.load(client: client(all: [Self.trip("k", kept: true)]), cache: cache) { shown.append($0.continueTrip?.trip.id) }
    #expect(shown == [nil, "k"])
    let written = await cache.get(Loci_Trip_ListTripsResponse.self, kind: .trips, id: "all")?.value.trips
    #expect(written?.map(\.hasSavedAt) == [true])
  }

  @Test func offlineKeepsTheCachedBand() async throws {
    let cache = try await cache(all: [Self.trip("k", kept: true)])
    var shown: [String?] = []
    await HomeTripBand.load(client: client(all: nil), cache: cache) { shown.append($0.continueTrip?.trip.id) }
    #expect(shown == ["k", "k"])
  }
}
