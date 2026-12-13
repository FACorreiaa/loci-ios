import Connect
import Foundation
import LociConnectProto
import Testing

@testable import loci

struct TripEditWireTests {
  private static let editHeader = ["X-Loci-Quota-Reason": ["edit_daily_limit"]]

  @Test func theProtoHasTheTripEditSymbols() {  // regression pin
    #expect(Loci_Chat_ClientCapability.tripEdit.rawValue == 2)
    #expect(Loci_Chat_ChatIntent.search.rawValue == 2)
    #expect(Loci_Assistant_AssistantCapability.tripEdit.rawValue == 1)
    var payload = Loci_Chat_TripEditPayload()
    payload.appliedVersion = 4
    #expect(payload.appliedVersion == 4)
  }

  @Test func aSurfaceAddsTheCapabilityAndWithoutItTheRequestIsTodays() async {
    var envelope = SearchEnvelope(requestId: "r", query: "add a cafe", startedAt: .now, finished: false, notified: false)
    #expect(await SearchSessionController.request(from: envelope, resuming: false).capabilities == [.hotelComparison])
    envelope.surface = .discover
    envelope.intent = "search"
    let request = await SearchSessionController.request(from: envelope, resuming: false)
    #expect(request.capabilities == [.hotelComparison, .tripEdit])
    #expect(request.intent == .search)
    envelope.sessionId = "s1"
    envelope.lastEventId = "e3"
    let resumed = await SearchSessionController.request(from: envelope, resuming: true)
    #expect(resumed.capabilities == [.hotelComparison, .tripEdit] && resumed.intent == .search)
  }

  @Test func anEnvelopeStoredByAnOlderBuildDecodes() throws {
    let old = #"{"requestId":"r","query":"q","startedAt":0,"finished":false,"notified":false}"#
    let envelope = try JSONDecoder().decode(SearchEnvelope.self, from: Data(old.utf8))
    #expect(envelope.surface == nil && envelope.intent == nil && envelope.tripOnly == nil)
  }

  @Test func aSurfaceSurvivesTheStore() {
    let store = SearchStore(directory: FileManager.default.temporaryDirectory.appending(path: "loci-wire-\(UUID().uuidString)"))
    var envelope = SearchEnvelope(requestId: "r", query: "q", startedAt: Date(timeIntervalSince1970: 0), finished: false, notified: false)
    envelope.surface = .results(sessionId: "s1")
    envelope.intent = "search"
    envelope.tripOnly = true
    store.save(envelope)
    #expect(store.loadEnvelope() == envelope)
  }

  @Test func typedErrorsComeFromTheCodeAndHeader() {
    #expect(TripStreamError(ConnectError(code: .aborted, message: "anything at all", exception: nil)) == .inFlight("anything at all"))
    let silent = ConnectError(code: .aborted, message: nil, exception: nil)
    #expect(TripStreamError(silent) == .inFlight("Still working on your last message. Try again in a moment."))
    let cap = ConnectError(code: .resourceExhausted, message: "server words", exception: nil, details: [], metadata: Self.editHeader)
    #expect(TripStreamError(cap) == .editLimit("server words"))
    let bare = ConnectError(code: .resourceExhausted, message: nil, exception: nil, details: [], metadata: Self.editHeader)
    #expect(TripStreamError(bare) == .editLimit("You've used today's AI edits. You can still edit the trip by hand, or try again tomorrow."))
    let freeHeader = ["x-loci-quota-reason": ["free_daily_limit"]]
    let free = ConnectError(code: .resourceExhausted, message: "m", exception: nil, details: [], metadata: freeHeader)
    #expect(TripStreamError(free) == nil)
    #expect(TripStreamError(ConnectError(code: .failedPrecondition, message: "m", exception: nil)) == nil)
  }

  @Test func anEmptyServerMessageFallsBackToOurCopy() {  // final review M10
    let replanHeader = ["x-loci-quota-reason": [QuotaReason.replanDaily]]
    #expect(TripStreamError(ConnectError(code: .aborted, message: "", exception: nil)) == .inFlight(TripEditCopy.aborted))
    let edit = ConnectError(code: .resourceExhausted, message: " ", exception: nil, details: [], metadata: Self.editHeader)
    #expect(TripStreamError(edit) == .editLimit(TripEditCopy.editLimitFallback))
    #expect(APIError(connect: edit, fallback: "f") == .custom(TripEditCopy.editLimitFallback))
    let replan = ConnectError(code: .resourceExhausted, message: "", exception: nil, details: [], metadata: replanHeader)
    #expect(APIError(connect: replan, fallback: "f") == .custom(TripEditCopy.replanLimitFallback))
    #expect(TripActionError(replan, fallback: "f").userMessage == TripEditCopy.replanLimitFallback)
  }

  @Test func theEditCapIsReadFromTheTrailers() {
    let wire = ConnectError(code: .resourceExhausted, message: "m", exception: nil, details: [], metadata: [:])
    #expect(
      ChatStreamClient.streamError(code: .resourceExhausted, error: wire, trailers: Self.editHeader, capable: true) as? TripStreamError
        == .editLimit("m"))
    #expect(
      ChatStreamClient.streamError(code: .resourceExhausted, error: wire, trailers: Self.editHeader, capable: false) as? APIError == .custom("m"))
    #expect(ChatStreamClient.streamError(code: .aborted, error: nil, trailers: nil, capable: false) as? APIError == .conflict(nil))
  }

  @Test func theApplyPathKeepsTheLimitCopy() {
    func mapped(_ reason: String) -> APIError {
      let error = ConnectError(code: .resourceExhausted, message: nil, exception: nil, details: [], metadata: ["x-loci-quota-reason": [reason]])
      return APIError(connect: error, fallback: "f")
    }
    #expect(mapped("replan_daily_limit") == .custom("You've used today's AI re-plans. Try again tomorrow."))
    #expect(mapped("free_daily_limit") == .custom("You've used today's 10 free searches. They reset at midnight UTC."))
    #expect(mapped("fair_use") == .custom("You've hit today's fair-use limit. Access resets at midnight UTC."))
  }
}
