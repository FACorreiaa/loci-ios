import Connect
import Foundation
import LociConnectProto

/// Trip progress's calls over GamificationService, behind a seam for tests
/// (web: lib/api/trip-progress.ts). The errors keep their Connect code, so an
/// Unimplemented can switch the feature off.
nonisolated struct TripProgressClient: Sendable {
  var get: @Sendable (_ tripID: String) async throws(TripRPCError) -> Loci_Gamification_GetTripProgressResponse
  var markSeen: @Sendable (_ tripID: String, _ stopIDs: [String]) async throws(TripRPCError) -> Loci_Gamification_MarkSeenStopsResponse
  /// The finish heal's CompleteTripDay (`completeDayRequest`).
  var completeDay:
    @Sendable (_ tripID: String, _ dayID: String) async throws(TripRPCError) -> Loci_Gamification_CompleteTripDayResponse

  private static let service = Loci_Gamification_GamificationServiceClient(client: ConnectTransport.shared.protocolClient)

  static let live = TripProgressClient(
    get: { tripID throws(TripRPCError) in
      var request = Loci_Gamification_GetTripProgressRequest()
      request.tripID = tripID
      return try await TripAPI.call("Could not load your progress.", request) { await service.getTripProgress(request: $0, headers: [:]) }
    },
    markSeen: { tripID, stopIDs throws(TripRPCError) in
      let request = markSeenRequest(tripID: tripID, stopIDs: stopIDs)
      return try await TripAPI.call(TripProgressCopy.markSeenFailed, request) { await service.markSeenStops(request: $0, headers: [:]) }
    },
    completeDay: { tripID, dayID throws(TripRPCError) in
      let request = completeDayRequest(tripID: tripID, dayID: dayID)
      return try await TripAPI.call("Could not save the day.", request) { await service.completeTripDay(request: $0, headers: [:]) }
    }
  )

  /// The heal says no count of its own. The server trusts one only for a day
  /// with no mark left, which here means a day reopened since this phone last
  /// read the trip: with 0 it refuses that day instead of stamping it for good.
  static func completeDayRequest(
    tripID: String, dayID: String, timezone: String = TimeZone.current.identifier
  ) -> Loci_Gamification_CompleteTripDayRequest {
    var request = Loci_Gamification_CompleteTripDayRequest()
    request.tripID = tripID
    request.dayID = dayID
    request.stopsDone = 0
    request.timezone = timezone
    return request
  }

  /// The zone decides which local day a finish is stamped on.
  static func markSeenRequest(
    tripID: String, stopIDs: [String], timezone: String = TimeZone.current.identifier
  ) -> Loci_Gamification_MarkSeenStopsRequest {
    var request = Loci_Gamification_MarkSeenStopsRequest()
    request.tripID = tripID
    request.stopIds = stopIDs
    request.timezone = timezone
    return request
  }
}
