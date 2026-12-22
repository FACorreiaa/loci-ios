import Foundation
import LociConnectProto

/// Turning an older save into a trip.
nonisolated enum OlderSave {
  typealias Convert = @Sendable (String) async throws -> String

  /// The trip the save became, or nil when there is none: its chat is gone, its
  /// trip was deleted, or the server did not say in time. Asking again is safe,
  /// and it never fails, because the save itself can always be shown.
  static func tripID(
    for itineraryID: String, within limit: Duration = .seconds(8), convert: @escaping Convert = live
  ) async -> String? {
    await withTaskGroup(of: String?.self) { group in
      group.addTask { try? await convert(itineraryID) }
      group.addTask {
        try? await Task.sleep(for: limit)
        return nil
      }
      defer { group.cancelAll() }
      guard let first = await group.next(), let tripID = first, !tripID.isEmpty else { return nil }
      return tripID
    }
  }

  static let live: Convert = { itineraryID in
    var request = Loci_Itinerary_ConvertItineraryToTripRequest()
    request.itineraryID = itineraryID
    return try await rpc("Could not open this as a trip.", request) {
      await SavedAPI.itineraries.convertItineraryToTrip(request: $0, headers: [:])
    }.tripID
  }
}
