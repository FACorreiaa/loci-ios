import Connect
import Foundation
import LociConnectProto

/// The trip-tracking RPCs (kept trips, rename, days, notes, history, delete and
/// restore) as closures, so a store can be tested with a fake. Every RPC is
/// owner-only on the server.
nonisolated struct TripTrackingClient: Sendable {
  typealias Failure = TripRPCError

  var list: @Sendable (_ filter: Loci_Trip_TripListFilter, _ includeMember: Bool) async throws(Failure) -> [Loci_Trip_TripDraft]
  var get: @Sendable (_ tripID: String) async throws(Failure) -> Loci_Trip_TripDraft
  var setKept: @Sendable (_ tripID: String, _ kept: Bool) async throws(Failure) -> Loci_Trip_TripDraft
  var rename: @Sendable (_ tripID: String, _ title: String, _ baseVersion: Int64) async throws(Failure) -> Loci_Trip_TripDraft
  var delete: @Sendable (_ tripID: String) async throws(Failure) -> Void
  var restoreDeleted: @Sendable (_ tripID: String) async throws(Failure) -> Loci_Trip_TripDraft
  var addDay: @Sendable (_ tripID: String, _ afterDayID: String?, _ baseVersion: Int64) async throws(Failure) -> Loci_Trip_TripDraft
  var removeDay: @Sendable (_ tripID: String, _ dayID: String, _ baseVersion: Int64) async throws(Failure) -> Loci_Trip_TripDraft
  var setStopNote: @Sendable (_ tripID: String, _ stopID: String, _ note: String, _ baseVersion: Int64) async throws(Failure) -> Loci_Trip_TripDraft
  var versions: @Sendable (_ tripID: String) async throws(Failure) -> [Loci_Trip_TripVersion]
  var restoreVersion: @Sendable (_ tripID: String, _ version: Int64, _ baseVersion: Int64) async throws(Failure) -> Loci_Trip_TripDraft
  var copy: @Sendable (_ tripID: String) async throws(Failure) -> Loci_Trip_TripDraft
}

extension TripTrackingClient {
  static let live = {
    typealias API = TripTrackingAPI
    return TripTrackingClient(
      list: { filter, includeMember throws(TripRPCError) in
        let request = API.listRequest(filter: filter, includeMember: includeMember)
        return try await API.send("Could not load your trips.", request) { await TripAPI.client.listTrips(request: $0, headers: [:]) }.trips
      },
      get: { id throws(TripRPCError) in
        var request = Loci_Trip_GetTripRequest()
        request.tripID = id
        return try await API.send("Could not load the trip.", request) { await TripAPI.client.getTrip(request: $0, headers: [:]) }
      },
      setKept: { id, kept throws(TripRPCError) in
        try await API.send("Could not update the trip.", API.setKeptRequest(tripID: id, kept: kept)) {
          await TripAPI.client.setTripKept(request: $0, headers: [:])
        }
      },
      rename: { id, title, version throws(TripRPCError) in
        try await API.send("Could not rename the trip.", API.renameRequest(tripID: id, title: title, baseVersion: version)) {
          await TripAPI.client.renameTrip(request: $0, headers: [:])
        }
      },
      delete: { id throws(TripRPCError) in
        _ = try await API.send("Could not delete the trip.", API.deleteRequest(tripID: id)) {
          await TripAPI.client.deleteTrip(request: $0, headers: [:])
        }
      },
      restoreDeleted: { id throws(TripRPCError) in
        try await API.send("Could not restore the trip.", API.restoreDeletedRequest(tripID: id)) {
          await TripAPI.client.restoreDeletedTrip(request: $0, headers: [:])
        }
      },
      addDay: { id, after, version throws(TripRPCError) in
        try await API.send("Could not add a day.", API.addDayRequest(tripID: id, afterDayID: after, baseVersion: version)) {
          await TripAPI.client.addDay(request: $0, headers: [:])
        }
      },
      removeDay: { id, day, version throws(TripRPCError) in
        try await API.send("Could not remove the day.", API.removeDayRequest(tripID: id, dayID: day, baseVersion: version)) {
          await TripAPI.client.removeDay(request: $0, headers: [:])
        }
      },
      setStopNote: { id, stop, note, version throws(TripRPCError) in
        try await API.send("Could not save the note.", API.setStopNoteRequest(tripID: id, stopID: stop, note: note, baseVersion: version)) {
          await TripAPI.client.setStopNote(request: $0, headers: [:])
        }
      },
      versions: { id throws(TripRPCError) in
        try await API.send("Could not load the history.", API.versionsRequest(tripID: id)) {
          await TripAPI.client.listTripVersions(request: $0, headers: [:])
        }.versions
      },
      restoreVersion: { id, version, base throws(TripRPCError) in
        try await API.send("Could not restore that version.", API.restoreVersionRequest(tripID: id, version: version, baseVersion: base)) {
          await TripAPI.client.restoreTripVersion(request: $0, headers: [:])
        }
      },
      copy: { id throws(TripRPCError) in
        let copied = try await API.send("Could not copy the trip.", API.copyRequest(tripID: id)) {
          await TripAPI.client.copyTrip(request: $0, headers: [:])
        }
        return try await TripAPI.trip(id: copied.tripID)
      }
    )
  }()
}

/// The requests the tracking RPCs send, kept pure so each can be tested.
nonisolated enum TripTrackingAPI {
  static let pageSize: Int32 = 50

  // MARK: Request builders

  static func listRequest(filter: Loci_Trip_TripListFilter, includeMember: Bool) -> Loci_Trip_ListTripsRequest {
    var request = Loci_Trip_ListTripsRequest()
    request.pagination.page = 1
    request.pagination.pageSize = pageSize
    request.includeMember = includeMember
    request.filter = filter
    return request
  }

  static func setKeptRequest(tripID: String, kept: Bool) -> Loci_Trip_SetTripKeptRequest {
    var request = Loci_Trip_SetTripKeptRequest()
    request.tripID = tripID
    request.kept = kept
    return request
  }

  static func renameRequest(tripID: String, title: String, baseVersion: Int64) -> Loci_Trip_RenameTripRequest {
    var request = Loci_Trip_RenameTripRequest()
    request.tripID = tripID
    request.title = title
    request.baseVersion = baseVersion
    return request
  }

  static func deleteRequest(tripID: String) -> Loci_Trip_DeleteTripRequest {
    var request = Loci_Trip_DeleteTripRequest()
    request.tripID = tripID
    return request
  }

  static func restoreDeletedRequest(tripID: String) -> Loci_Trip_RestoreDeletedTripRequest {
    var request = Loci_Trip_RestoreDeletedTripRequest()
    request.tripID = tripID
    return request
  }

  static func addDayRequest(tripID: String, afterDayID: String?, baseVersion: Int64) -> Loci_Trip_AddDayRequest {
    var request = Loci_Trip_AddDayRequest()
    request.tripID = tripID
    request.baseVersion = baseVersion
    if let afterDayID { request.afterDayID = afterDayID }
    return request
  }

  static func removeDayRequest(tripID: String, dayID: String, baseVersion: Int64) -> Loci_Trip_RemoveDayRequest {
    var request = Loci_Trip_RemoveDayRequest()
    request.tripID = tripID
    request.dayID = dayID
    request.baseVersion = baseVersion
    return request
  }

  static func setStopNoteRequest(tripID: String, stopID: String, note: String, baseVersion: Int64) -> Loci_Trip_SetStopNoteRequest {
    var request = Loci_Trip_SetStopNoteRequest()
    request.tripID = tripID
    request.stopID = stopID
    request.note = note
    request.baseVersion = baseVersion
    return request
  }

  static func versionsRequest(tripID: String) -> Loci_Trip_ListTripVersionsRequest {
    var request = Loci_Trip_ListTripVersionsRequest()
    request.tripID = tripID
    request.pagination.page = 1
    request.pagination.pageSize = pageSize
    return request
  }

  static func restoreVersionRequest(tripID: String, version: Int64, baseVersion: Int64) -> Loci_Trip_RestoreTripVersionRequest {
    var request = Loci_Trip_RestoreTripVersionRequest()
    request.tripID = tripID
    request.version = version
    request.baseVersion = baseVersion
    return request
  }

  static func copyRequest(tripID: String) -> Loci_Trip_CopyTripRequest {
    var request = Loci_Trip_CopyTripRequest()
    request.tripID = tripID
    return request
  }

  /// `TripAPI.call`, but an Unimplemented answer first tells the capability
  /// store the server has gone back to an old build, then is rethrown.
  static func send<Input: Sendable, Output>(_ fallback: String, _ request: Input, _ call: @Sendable (Input) async -> ResponseMessage<Output>)
    async throws(TripRPCError) -> Output
  {
    do { return try await TripAPI.call(fallback, request, call) } catch {
      if error.isUnimplemented { await TripTrackingStore.shared.noteUnimplemented() }
      throw error
    }
  }
}
