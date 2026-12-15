import Connect
import CoreLocation
import Foundation
import LociConnectProto
import Testing

@testable import loci

struct FixDayRequestTests {
  private func connect(_ code: Code, header: String? = nil, message: String? = nil) -> ConnectError {
    let metadata = header.map { ["x-loci-quota-reason": [$0]] } ?? [:]
    return ConnectError(code: code, message: message, exception: nil, details: [], metadata: metadata)
  }

  @Test func aFixRequestAlwaysCarriesTheZoneDayVersionAndID() {
    let r = FixDayClient.request(
      tripID: "t1",
      dayID: "d1",
      reason: .raining,
      stopID: nil,
      position: nil,
      baseVersion: 7,
      requestID: "r1",
      timezone: "Europe/Lisbon"
    )
    #expect(r.timezone == "Europe/Lisbon")
    #expect(r.tripID == "t1")
    #expect(r.dayID == "d1")
    #expect(r.baseVersion == 7)
    #expect(r.requestID == "r1")
    #expect(r.reason == .raining)
    #expect(!r.hasLatitude && !r.hasLongitude && !r.hasStopID)
  }

  @Test func aPositionAndAClosedStopAreSentWhenGiven() {
    let r = FixDayClient.request(
      tripID: "t1",
      dayID: "d1",
      reason: .closed,
      stopID: "s2",
      position: CLLocationCoordinate2D(latitude: 38.7, longitude: -9.1),
      baseVersion: 1,
      requestID: "r2",
      timezone: "Europe/Lisbon"
    )
    #expect(r.hasLatitude && r.hasLongitude)
    #expect(r.latitude == 38.7 && r.longitude == -9.1)
    #expect(r.stopID == "s2")
  }

  @Test func theDefaultZoneIsTheDevicesOwn() {
    let r = FixDayClient.request(tripID: "t", dayID: "d", reason: .runningLate, stopID: nil, position: nil, baseVersion: 1, requestID: "r")
    #expect(r.timezone == TimeZone.current.identifier)
    let p = FixDayClient.proposal(tripID: "t", dayID: "d", reason: .cutOne, stopID: nil, baseVersion: 1)
    #expect(p.timezone == TimeZone.current.identifier)
  }

  @Test func aProposalCarriesAFixDayActionAndTheZone() {
    let p = FixDayClient.proposal(tripID: "t1", dayID: "d1", reason: .cutOne, stopID: nil, baseVersion: 3, timezone: "Asia/Tokyo")
    #expect(p.action.fixDay.reason == .cutOne)
    #expect(p.action.fixDay.dayID == "d1")
    #expect(p.action.fixDay.stopID.isEmpty)
    #expect(p.tripID == "t1")
    #expect(p.baseVersion == 3)
    #expect(p.timezone == "Asia/Tokyo")
  }

  @MainActor
  @Test func chatRequestsCarryTheZone() {
    let envelope = SearchEnvelope(requestId: "r", query: "q", startedAt: Date(timeIntervalSince1970: 0), finished: false, notified: false)
    let r = SearchSessionController.request(from: envelope, resuming: false, timezone: "Asia/Tokyo")
    #expect(r.timezone == "Asia/Tokyo")
    #expect(SearchSessionController.request(from: envelope, resuming: true).timezone == TimeZone.current.identifier)
  }

  @Test func confirmingACardCarriesTheZone() {
    let r = ConnectTripActionService.request(proposalID: "p1", option: 1, baseVersion: 4, timezone: "Europe/Paris")
    #expect(r.timezone == "Europe/Paris")
    #expect(r.proposalID == "p1")
    #expect(r.optionIndex == 1)
    #expect(r.baseVersion == 4)
    #expect(ConnectTripActionService.request(proposalID: "p1", option: nil, baseVersion: 4).timezone == TimeZone.current.identifier)
  }

  @Test func askLociConfirmCarriesTheZone() {
    let r = ConnectAskLociService.confirmRequest(proposalID: "p1", option: 2, timezone: "America/New_York")
    #expect(r.timezone == "America/New_York")
    #expect(r.proposalID == "p1")
    #expect(r.optionIndex == 2)
    #expect(ConnectAskLociService.confirmRequest(proposalID: "p1", option: nil).timezone == TimeZone.current.identifier)
  }

  @Test func errorsComeFromTheCodeAndTheHeaderNotTheText() {
    #expect(FixDayError(connect(.resourceExhausted, header: "edit_daily_limit", message: nil)) == .limit(TripEditCopy.editLimitFallback))
    #expect(FixDayError(connect(.resourceExhausted, header: "edit_daily_limit", message: "Server words")) == .limit("Server words"))
    #expect(FixDayError(connect(.resourceExhausted, header: "free_daily_limit")) == .other)
    // Final review 6: Aborted is a refusal with the server's line (web's sayError), never a retried conflict.
    #expect(FixDayError(connect(.aborted)) == .refused(TripEditCopy.aborted))
    #expect(FixDayError(connect(.aborted, message: "Still busy with that one.")) == .refused("Still busy with that one."))
    #expect(FixDayError(connect(.failedPrecondition, message: "version")) == .conflict)
    #expect(FixDayError(connect(.unimplemented)) == .switchedOff)
    #expect(FixDayError(connect(.invalidArgument, message: "fixes are for today only")) == .notToday)
    // Web: any other InvalidArgument is a refusal too, shown as the failed line, never as the server's text.
    #expect(FixDayError(connect(.invalidArgument, message: "day_id: value must be a valid UUID")) == .refused(TripEditCopy.fixFailed))
    #expect(FixDayError(connect(.notFound)) == .other)
    #expect(FixDayError(connect(.permissionDenied)) == .other)
    #expect(FixDayError(connect(.unavailable)) == .offline)
    #expect(FixDayError(connect(.deadlineExceeded)) == .offline)
    #expect(FixDayError(connect(.unknown)) == .offline)
    #expect(FixDayError(connect(.canceled)) == .cancelled)
    #expect(FixDayError(connect(.internalError, message: "boom")) == .other)
    #expect(FixDayError(nil as ConnectError?) == .other)
  }

  @Test func aTripRPCErrorMapsByCodeWithoutALimit() {
    #expect(FixDayError(TripRPCError(code: .aborted, message: "x")) == .refused("x"))
    #expect(FixDayError(TripRPCError(code: .unimplemented, message: "x")) == .switchedOff)
    #expect(FixDayError(TripRPCError(code: .invalidArgument, message: "today only")) == .notToday)
    #expect(FixDayError(TripRPCError(code: .unavailable, message: "x")) == .offline)
    #expect(FixDayError(TripRPCError(code: nil, message: "x")) == .offline)
    #expect(FixDayError(TripRPCError(code: .canceled, message: "x")) == .cancelled)
    #expect(FixDayError(TripRPCError(code: .resourceExhausted, message: "x")) == .other)
  }
}
