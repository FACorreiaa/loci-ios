import Foundation
import LociConnectProto
import SwiftProtobuf
import Testing

@testable import loci

/// The controller's seams change nothing it did: all of these are regression pins.
@MainActor struct SearchControllerSeamTests {
  @Test func aScriptedSearchCompletesAsBefore() async throws {
    let h = ControllerHarness([
      [.event(Events.start("s1", domain: .accommodation)), .event(Events.hotels(["A"], id: "e1")), .event(Events.complete("s1", id: "e2"))]
    ])
    try await h.controller.start(query: "hotels in Porto", useDefaultProfile: false)
    await h.controller.waitUntilIdle()
    #expect(h.controller.state.status == .completed)
    #expect(h.controller.state.hotels.count == 1)
    #expect(h.controller.startedLink?.sessionId == "s1")
    #expect(h.store.loadEnvelope() == nil)
    #expect(h.stream.requests.count == 1)
    #expect(h.captured == [.itineraryFinished])
  }

  @Test func aDropWithASessionPollsTheStoredSession() async throws {
    var itinerary = Loci_Chat_AiCityResponse()
    itinerary.sessionID = "s1"
    var session = Loci_Chat_ChatSession()
    session.currentItinerary = itinerary
    session.updatedAt = .init(date: Date())
    let stored = session
    let h = ControllerHarness(
      [[.event(Events.start("s1", domain: .itinerary)), .fail(APIError.network("x"))]],
      session: { _ in stored }
    )
    try await h.controller.start(query: "3 days in Porto", useDefaultProfile: false)
    await h.controller.waitUntilIdle()
    #expect(h.controller.state.status == .completed)
    #expect(h.stream.requests.count == 1)
    #expect(h.sessionReads == 1)
  }

  @Test func aDropWithNoSessionIsStillTheOldFailure() async throws {
    let h = ControllerHarness([[.fail(APIError.network("x"))]])
    try await h.controller.start(query: "3 days in Porto", useDefaultProfile: false)
    await h.controller.waitUntilIdle()
    guard case .failed = h.controller.state.status else {
      Issue.record("expected .failed, got \(h.controller.state.status)")
      return
    }
    #expect(h.stream.requests.count == 1)
    #expect(h.sessionReads == 0)
  }

  @Test func aPollWithNoAnswerGivesUpAtTheDeadline() async throws {
    let h = ControllerHarness([[.event(Events.start("s1", domain: .itinerary)), .fail(APIError.network("x"))]])
    try await h.controller.start(query: "3 days in Porto", useDefaultProfile: false)
    await h.controller.waitUntilIdle()
    #expect(h.controller.state.status == .failed("This search didn't finish. Try it again."))
    #expect(!h.slept.isEmpty)
    #expect(h.slept.count < 100)
  }
}
