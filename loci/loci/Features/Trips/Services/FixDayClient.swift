import Connect
import CoreLocation
import Foundation
import LociConnectProto

/// Why a Fix my day call did not land, told by the Connect code (and the quota
/// header), never by the server's text. One refusal match exists, by controller
/// ruling: InvalidArgument whose message says "today only". Any other
/// InvalidArgument is refused with the failed line, and Aborted with the
/// server's own line, as web does.
nonisolated enum FixDayError: Error, Equatable, Sendable {
  case limit(String)
  case conflict
  case switchedOff
  case notToday
  /// The server refused this fix; the line to show.
  case refused(String)
  case offline
  case cancelled
  case other

  /// The one table. A nil `code` is a failure with no answer at all.
  static func map(code: Code?, message: String?, quota: String?) -> FixDayError {
    switch code {
    case .resourceExhausted:
      quota == QuotaReason.editDaily ? .limit(TripEditCopy.server(message, else: TripEditCopy.editLimitFallback)) : .other
    case .failedPrecondition: .conflict
    // Not a conflict: a retry under a new request id could start a second fix. Web shows the server's line.
    case .aborted: .refused(TripEditCopy.server(message, else: TripEditCopy.aborted))
    case .unimplemented: .switchedOff
    case .invalidArgument: (message ?? "").contains("today only") ? .notToday : .refused(TripEditCopy.fixFailed)
    case .unavailable, .deadlineExceeded, .unknown, nil: .offline
    case .canceled: .cancelled
    default: .other
    }
  }

  init(_ error: ConnectError?) {
    guard let error else {
      self = .other
      return
    }
    self = Self.map(code: error.code, message: error.message, quota: QuotaReason.of(error))
  }

  init(_ error: TripRPCError) {
    self = Self.map(code: error.code, message: error.message, quota: nil)
  }
}

/// Fix my day's three calls, injectable so the model can be tested.
nonisolated struct FixDayClient: Sendable {
  var fix: @Sendable (Loci_Trip_FixDayRequest) async throws(FixDayError) -> Loci_Trip_FixDayResponse
  var propose: @Sendable (Loci_Chat_ProposeTripChangeRequest) async throws(FixDayError) -> Loci_Chat_ActionProposal
  var trip: @Sendable (_ id: String) async throws(FixDayError) -> Loci_Trip_TripDraft

  static let live = FixDayClient(
    fix: { request throws(FixDayError) in
      let client = Loci_Trip_TripServiceClient(client: ConnectTransport.shared.protocolClient)
      let response = await withAuthRetry { await client.fixDay(request: request, headers: [:]) }
      if let message = response.message { return message }
      throw FixDayError(response.error)
    },
    propose: { request throws(FixDayError) in
      let client = Loci_Chat_ChatServiceClient(client: ConnectTransport.shared.protocolClient)
      let response = await withAuthRetry { await client.proposeTripChange(request: request, headers: [:]) }
      if let message = response.message { return message }
      throw FixDayError(response.error)
    },
    trip: { id throws(FixDayError) in
      do throws(TripRPCError) {
        return try await TripAPI.trip(id: id)
      } catch {
        throw FixDayError(error)
      }
    }
  )

  /// A fix always says which zone "today" is read in.
  static func request(
    tripID: String,
    dayID: String,
    reason: Loci_Trip_FixReason,
    stopID: String?,
    position: CLLocationCoordinate2D?,
    baseVersion: Int64,
    requestID: String,
    timezone: String = TimeZone.current.identifier
  ) -> Loci_Trip_FixDayRequest {
    var request = Loci_Trip_FixDayRequest()
    request.tripID = tripID
    request.dayID = dayID
    request.reason = reason
    if let stopID { request.stopID = stopID }
    if let position {
      request.latitude = position.latitude
      request.longitude = position.longitude
    }
    request.timezone = timezone
    request.baseVersion = baseVersion
    request.requestID = requestID
    return request
  }

  /// A co-planner's fix goes to the owner as a suggestion.
  static func proposal(
    tripID: String,
    dayID: String,
    reason: Loci_Trip_FixReason,
    stopID: String?,
    baseVersion: Int64,
    timezone: String = TimeZone.current.identifier
  ) -> Loci_Chat_ProposeTripChangeRequest {
    var fix = Loci_Chat_FixDayAction()
    fix.reason = reason
    fix.dayID = dayID
    fix.stopID = stopID ?? ""
    var action = Loci_Chat_TripAction()
    action.fixDay = fix
    return TripProposalsAPI.request(tripID: tripID, baseVersion: baseVersion, action: action, timezone: timezone)
  }
}
