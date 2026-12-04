import Foundation
import LociConnectProto
import SwiftProtobuf
import Testing

@testable import loci

/// A trip turn run by `SearchSessionController`: the handled end, the state it
/// puts back, and the three continuations (Search instead, pick, Try again).
@MainActor struct TripTurnControllerTests {
  private static let trip = TripEvents.trip(version: 4, stops: [("s1", "Cafe A Brasileira", 1)])
  private static let appliedPayload = TripEvents.payload(prior: 3, applied: 4, summary: "Added a cafe.", added: ["s1"], trip: trip)

  private static func candidate(_ id: String, _ title: String) -> Loci_Chat_TripCandidate {
    var candidate = Loci_Chat_TripCandidate()
    candidate.tripID = id
    candidate.title = title
    candidate.cityName = title
    candidate.dayCount = 2
    return candidate
  }

  private static var pick: Loci_Chat_StreamEvent {
    TripEvents.tripPick([candidate("t1", "Lisbon"), candidate("t2", "Porto")], id: "e1")
  }

  private static func edit(tripID: String = "t1", id: String) -> FakeChatStream.Step {
    let trip = TripEvents.trip(id: tripID, version: 4, stops: [("s1", "Cafe A Brasileira", 1)])
    let payload = TripEvents.payload(tripID: tripID, prior: 3, applied: 4, summary: "Added a cafe.", added: ["s1"], trip: trip)
    return .event(TripEvents.tripEdit(payload, id: id))
  }

  /// A finished hotels search in session s1, the page a follow-up is typed on.
  private static let hotelsSearch: [FakeChatStream.Step] = [
    .event(Events.start("s1", domain: .accommodation)), .event(Events.hotels(["A"], id: "e1")), .event(Events.complete("s1", id: "e2")),
  ]

  private static func loadFromSession(_ session: String, id: String) -> Loci_Chat_StreamEvent {
    var event = Loci_Chat_StreamEvent()
    event.eventID = id
    event.complete.sessionID = session
    event.complete.loadFromSession = true
    return event
  }

  private static func storedSession(_ id: String) -> Loci_Chat_ChatSession {
    var itinerary = Loci_Chat_AiCityResponse()
    itinerary.sessionID = id
    itinerary.generalCityData.city = "Porto"
    var session = Loci_Chat_ChatSession()
    session.currentItinerary = itinerary
    session.updatedAt = .init(date: Date())
    return session
  }

  // MARK: - The handled end

  @Test func aHandledTurnEndsWithTheCardAndNoSearchSideEffects() async throws {
    let h = ControllerHarness([[.event(TripEvents.tripEdit(Self.appliedPayload, id: "e1")), .event(Events.complete("", id: "e2"))]])
    try await h.controller.start(query: "add a cafe", useDefaultProfile: false, surface: .discover)
    await h.controller.waitUntilIdle()
    #expect(h.controller.tripTurn?.edit?.state == .applied)
    #expect(h.controller.state.status == .idle && h.controller.startedLink == nil)
    try #require(h.stream.requests.count == 1)
    #expect(h.applied.map(\.key) == [h.stream.requests[0].requestID])
    #expect(h.notified.isEmpty && h.captured.isEmpty && h.store.loadEnvelope() == nil)
    #expect(h.controller.currentSurface == .discover)
  }

  @Test func theFinishPlanSkipsEverythingForAHandledTurn() {
    #expect(
      SearchSessionController.finishPlan(
        handled: true, completed: true, hasResult: true, isViewing: true, notified: false, isRegistered: false, hasLink: true
      ) == .init(savesResult: false, countsItinerary: false, promptsReview: false, notifies: false)
    )
    #expect(
      SearchSessionController.finishPlan(
        handled: false, completed: true, hasResult: true, isViewing: false, notified: false, isRegistered: false, hasLink: true
      ) == .init(savesResult: true, countsItinerary: true, promptsReview: false, notifies: true)
    )
  }

  @Test func aHandledFollowUpPutsThePageBack() async throws {
    let h = ControllerHarness([Self.hotelsSearch, [Self.edit(id: "e3"), .event(Events.complete("", id: "e4"))]])
    try await h.controller.start(query: "hotels in Porto", useDefaultProfile: false)
    await h.controller.waitUntilIdle()
    try await h.controller.start(query: "add a cafe", sessionId: "s1", useDefaultProfile: false, surface: .results(sessionId: "s1"))
    await h.controller.waitUntilIdle()
    #expect(h.controller.state.sessionId == "s1" && h.controller.state.hotels.count == 1 && h.controller.state.status == .completed)
    #expect(h.controller.tripTurn?.surface == .results(sessionId: "s1"))
    #expect(h.controller.tripTurn?.edit != nil)
  }

  @Test func aHandledFollowUpWithNoPriorStateLetsThePageFallBack() async throws {  // Review Focus 2
    let h = ControllerHarness([[Self.edit(id: "e1"), .event(Events.complete("", id: "e2"))]])
    try await h.controller.start(query: "add a cafe", sessionId: "s9", useDefaultProfile: false, surface: .results(sessionId: "s9"))
    await h.controller.waitUntilIdle()
    #expect(h.controller.state.sessionId == nil)  // the page's own restored copy shows again
    #expect(h.controller.tripTurn?.edit != nil)
  }

  @Test func aCompleteOnlyTurnLeavesTheSavedResultAndThePageAlone() async throws {  // ruling 9
    let h = ControllerHarness([Self.hotelsSearch, [.event(Events.complete("", id: "e9"))]])
    try await h.controller.start(query: "hotels in Porto", useDefaultProfile: false)
    await h.controller.waitUntilIdle()
    let resultURL = h.store.directory.appending(path: "result-s1.bin")
    let before = try Data(contentsOf: resultURL)
    try await h.controller.start(query: "do that again", sessionId: "s1", useDefaultProfile: false, surface: .results(sessionId: "s1"))
    await h.controller.waitUntilIdle()
    #expect(try Data(contentsOf: resultURL) == before)
    #expect(h.controller.state.hotels.count == 1)
    #expect(h.controller.tripTurn?.showsHandledCopy == true)
    #expect(h.captured.count == 1)  // the first search only: finish() did not run again on the state put back
  }

  @Test func aLoadFromSessionCompleteIsNotAHandledTurn() async throws {  // ruling 9, the other side
    let envelope = SearchEnvelope(
      sessionId: "s1",
      requestId: "r1",
      lastEventId: "e2",
      query: "3 days in Porto",
      startedAt: Date(),
      finished: false,
      notified: false,
      surface: .discover,
      tripOnly: false
    )
    let stored = Self.storedSession("s1")
    let h = ControllerHarness([[.event(Self.loadFromSession("s1", id: "e3"))]], envelope: envelope, session: { _ in stored })
    h.controller.sceneDidBecomeActive()
    await h.controller.waitUntilIdle()
    try #require(h.stream.requests.count == 1)
    #expect(h.stream.requests[0].resumeToken == "e2")
    #expect(h.controller.state.status == .completed && h.controller.state.itinerary != nil)
    #expect(h.controller.state.sessionId == "s1")  // not put back to an empty state as a handled turn would be

    // Without a resume, so the loadFromSession clause is what decides.
    let fresh = ControllerHarness([[.event(Self.loadFromSession("s1", id: "e1"))]], session: { _ in stored })
    try await fresh.controller.start(query: "more", sessionId: "s1", useDefaultProfile: false, surface: .results(sessionId: "s1"))
    await fresh.controller.waitUntilIdle()
    #expect(fresh.controller.state.status == .completed && fresh.controller.state.sessionId == "s1")
    #expect(FileManager.default.fileExists(atPath: fresh.store.directory.appending(path: "result-s1.bin").path))
  }

  @Test func aSearchFromACapableBoxIsStillASearch() async throws {
    let h = ControllerHarness([Self.hotelsSearch])
    try await h.controller.start(query: "hotels in Porto", useDefaultProfile: false, surface: .discover)
    await h.controller.waitUntilIdle()
    #expect(h.controller.state.status == .completed)
    #expect(h.controller.startedLink?.sessionId == "s1")
    #expect(FileManager.default.fileExists(atPath: h.store.directory.appending(path: "result-s1.bin").path))
    #expect(h.controller.tripTurn?.isVisible == false)
    #expect(h.captured == [.itineraryFinished])
  }

  @Test func aNewTypedMessageClearsTheOldCard() async throws {
    let h = ControllerHarness([[Self.edit(id: "e1"), .event(Events.complete("", id: "e2"))], [.hang]])
    try await h.controller.start(query: "add a cafe", useDefaultProfile: false, surface: .discover)
    await h.controller.waitUntilIdle()
    #expect(h.controller.tripTurn?.edit != nil)
    try await h.controller.start(query: "add a bar", useDefaultProfile: false, surface: .discover)
    #expect(h.controller.tripTurn != nil && h.controller.tripTurn?.edit == nil)
    try #require(h.stream.requests.count == 2)
    #expect(h.controller.tripTurn?.requestId == h.stream.requests[1].requestID && h.controller.tripTurn?.text == "add a bar")
    h.controller.stop()
  }

  // MARK: - Search instead

  @Test func searchInsteadSendsASearchWithANewIdAndKeepsTheCard() async throws {
    let h = ControllerHarness([
      [Self.edit(id: "e1"), .event(Events.complete("", id: "e2"))],
      [.event(Events.start("s2", domain: .general)), .event(Events.complete("s2", id: "e3"))],
    ])
    try await h.controller.start(query: "add a cafe", useDefaultProfile: false, surface: .discover)
    await h.controller.waitUntilIdle()
    h.controller.searchInstead()
    await h.controller.waitUntilIdle()
    try #require(h.stream.requests.count == 2)
    let second = h.stream.requests[1]
    #expect(second.intent == .search && second.requestID != h.stream.requests[0].requestID && second.tripID.isEmpty)
    #expect(second.message == "add a cafe" && second.capabilities.contains(.tripEdit))
    #expect(h.controller.tripTurn?.searchedInstead == true && h.controller.tripTurn?.edit != nil)
  }

  @Test func searchInsteadTappedTwiceSendsOneSearch() async throws {  // ruling 5
    let h = ControllerHarness([
      [Self.edit(id: "e1"), .event(Events.complete("", id: "e2"))],
      [.event(Events.start("s2", domain: .general)), .event(Events.complete("s2", id: "e3"))],
    ])
    try await h.controller.start(query: "add a cafe", useDefaultProfile: false, surface: .discover)
    await h.controller.waitUntilIdle()
    #expect(h.controller.searchInstead())
    #expect(!h.controller.searchInstead())
    await h.controller.waitUntilIdle()
    #expect(h.stream.requests.count == 2)
    #expect(!h.controller.searchInstead())  // once done, still once
  }

  @Test func searchInsteadFinishesAsASearch() async throws {
    let h = ControllerHarness([
      [Self.edit(id: "e1"), .event(Events.complete("", id: "e2"))],
      [.event(Events.start("s2", domain: .accommodation)), .event(Events.hotels(["A"], id: "e3")), .event(Events.complete("s2", id: "e4"))],
    ])
    try await h.controller.start(query: "add a cafe", useDefaultProfile: false, surface: .discover)
    await h.controller.waitUntilIdle()
    #expect(h.controller.searchInstead())
    await h.controller.waitUntilIdle()
    #expect(FileManager.default.fileExists(atPath: h.store.directory.appending(path: "result-s2.bin").path))
    #expect(h.captured == [.itineraryFinished] && h.store.loadEnvelope() == nil)
    #expect(h.controller.state.status == .completed && h.notified.map(\.sessionId) == ["s2"])
  }

  @Test func aSearchInsteadNamesItsSession() async throws {
    let h = ControllerHarness([
      [Self.edit(id: "e1"), .event(Events.complete("", id: "e2"))],
      [.event(Events.start("s2", domain: .general)), .event(Events.complete("s2", id: "e3"))],
    ])
    try await h.controller.start(query: "add a cafe", useDefaultProfile: false, surface: .discover)
    await h.controller.waitUntilIdle()
    #expect(h.controller.startedLink == nil)
    h.controller.searchInstead()
    await h.controller.waitUntilIdle()
    #expect(h.controller.startedLink?.sessionId == "s2")
  }

  // MARK: - Pick

  @Test func aPickResendsTheMessageWithTheTrip() async throws {
    let h = ControllerHarness([
      [.event(Self.pick), .event(Events.complete("", id: "e2"))],
      [Self.edit(tripID: "t2", id: "e3"), .event(Events.complete("", id: "e4"))],
    ])
    try await h.controller.start(query: "add a cafe", useDefaultProfile: false, surface: .discover)
    await h.controller.waitUntilIdle()
    h.controller.pick(tripID: "t2")
    h.controller.pick(tripID: "t1")
    await h.controller.waitUntilIdle()
    try #require(h.stream.requests.count == 2)
    #expect(h.stream.requests[1].tripID == "t2" && h.stream.requests[1].intent == .unspecified)
    #expect(h.stream.requests[1].message == "add a cafe" && h.stream.requests[1].requestID != h.stream.requests[0].requestID)
    #expect(h.controller.tripTurn?.pickedTripID == "t2" && h.controller.tripTurn?.edit?.tripID == "t2")
  }

  @Test func aPickOnADeletedTripShowsTheErrorOnceAndFreesTheRows() async throws {  // ruling 6
    let h = ControllerHarness([
      [.event(Self.pick), .event(Events.complete("", id: "e2"))],
      [.fail(APIError.notFound("That trip is gone."))],
    ])
    try await h.controller.start(query: "add a cafe", useDefaultProfile: false, surface: .discover)
    await h.controller.waitUntilIdle()
    h.controller.pick(tripID: "t2")
    await h.controller.waitUntilIdle()
    #expect(h.controller.tripTurn?.notice == .failed("That trip is gone."))
    #expect(h.controller.tripTurn?.pickedTripID == nil && h.controller.tripTurn?.pick.count == 2)
    #expect(h.controller.state.failureMessage == nil && h.stream.requests.count == 2)
    #expect(h.store.loadEnvelope() == nil && h.notified.isEmpty && h.captured.isEmpty)
  }

  @Test func tryingAFailedPickAgainHoldsTheRows() async throws {
    let h = ControllerHarness([
      [.event(Self.pick), .event(Events.complete("", id: "e2"))],
      [.fail(APIError.custom("boom"))],
      [Self.edit(tripID: "t2", id: "e3"), .event(Events.complete("", id: "e4"))],
    ])
    try await h.controller.start(query: "add a cafe", useDefaultProfile: false, surface: .discover)
    await h.controller.waitUntilIdle()
    h.controller.pick(tripID: "t2")
    await h.controller.waitUntilIdle()
    #expect(h.controller.tripTurn?.pickedTripID == nil)  // ruling 6: freed while nothing was applied
    h.controller.retry()
    #expect(h.controller.tripTurn?.pickedTripID == "t2")  // held again while the retry runs
    await h.controller.waitUntilIdle()
    try #require(h.stream.requests.count == 3)
    #expect(h.stream.requests[2].requestID == h.stream.requests[1].requestID && h.stream.requests[2].tripID == "t2")
    #expect(h.controller.tripTurn?.pickedTripID == "t2" && h.controller.tripTurn?.edit?.state == .applied)
    h.controller.pick(tripID: "t1")
    await h.controller.waitUntilIdle()
    #expect(h.stream.requests.count == 3)
  }

  @Test func aPickThatAppliedAnEditKeepsItsRowsThroughAnError() async throws {
    let h = ControllerHarness([
      [.event(Self.pick), .event(Events.complete("", id: "e2"))],
      [Self.edit(tripID: "t2", id: "e3"), .event(Events.error("boom", id: "e4"))],
    ])
    try await h.controller.start(query: "add a cafe", useDefaultProfile: false, surface: .discover)
    await h.controller.waitUntilIdle()
    h.controller.pick(tripID: "t2")
    await h.controller.waitUntilIdle()
    #expect(h.controller.tripTurn?.notice == .failed("boom") && h.controller.tripTurn?.edit?.state == .applied)
    #expect(h.controller.tripTurn?.pickedTripID == "t2")
    h.controller.pick(tripID: "t1")
    await h.controller.waitUntilIdle()
    #expect(h.stream.requests.count == 2)
  }

  @Test func aPickAfterSearchInsteadIsNotASearch() async throws {  // a search is charged
    let h = ControllerHarness([
      [.event(Self.pick), .event(Events.complete("", id: "e2"))],
      [.event(Events.start("s2", domain: .general)), .event(Events.complete("s2", id: "e3"))],
      [Self.edit(tripID: "t2", id: "e4"), .event(Events.complete("", id: "e5"))],
    ])
    try await h.controller.start(query: "add a cafe", useDefaultProfile: false, surface: .discover)
    await h.controller.waitUntilIdle()
    #expect(h.controller.searchInstead())
    await h.controller.waitUntilIdle()
    h.controller.pick(tripID: "t2")
    await h.controller.waitUntilIdle()
    try #require(h.stream.requests.count == 3)
    #expect(h.stream.requests[1].intent == .search)
    #expect(h.stream.requests[2].intent == .unspecified && h.stream.requests[2].tripID == "t2")
  }

  @Test func aContinuationIsOnDiskWhileItRuns() async throws {
    let h = ControllerHarness([[.event(Self.pick), .event(Events.complete("", id: "e2"))], [.hang]])
    try await h.controller.start(query: "add a cafe", useDefaultProfile: false, surface: .discover)
    await h.controller.waitUntilIdle()
    h.advance(90)
    h.controller.pick(tripID: "t2")
    let stored = h.store.loadEnvelope()
    #expect(stored?.finished == false && stored?.notified == false && stored?.tripId == "t2")
    try #require(h.stream.requests.count == 2)
    #expect(stored?.requestId == h.stream.requests[1].requestID && stored?.requestId != h.stream.requests[0].requestID)
    #expect(abs((stored?.startedAt ?? .distantPast).timeIntervalSince(h.now)) < 0.001)
    #expect(stored?.tripOnly == nil && stored?.lastEventId == nil && stored?.surface == .discover)
    h.controller.stop()
  }

  // MARK: - Try again

  @Test func tryAgainReusesTheIdIntentAndTrip() async throws {  // ruling 7, web P2
    let h = ControllerHarness([
      [Self.edit(id: "e1"), .event(Events.complete("", id: "e2"))],
      [.fail(APIError.custom("boom"))],
      [.event(Events.start("s2", domain: .general)), .event(Events.complete("s2", id: "e3"))],
    ])
    try await h.controller.start(query: "add a cafe", useDefaultProfile: false, surface: .discover)
    await h.controller.waitUntilIdle()
    h.controller.searchInstead()
    await h.controller.waitUntilIdle()  // fails: notice .failed
    #expect(h.controller.tripTurn?.notice == .failed("boom") && h.controller.state.failureMessage == nil)
    h.controller.retry()
    await h.controller.waitUntilIdle()
    try #require(h.stream.requests.count == 3)
    #expect(h.stream.requests[2].requestID == h.stream.requests[1].requestID)
    #expect(h.stream.requests[2].intent == .search && h.stream.requests[2].tripID.isEmpty)
    #expect(h.controller.tripTurn?.notice == nil && h.controller.state.status == .completed)
  }

  @Test func tryAgainWithoutANoticeSendsNothing() async throws {
    let h = ControllerHarness([[Self.edit(id: "e1"), .event(Events.complete("", id: "e2"))]])
    try await h.controller.start(query: "add a cafe", useDefaultProfile: false, surface: .discover)
    await h.controller.waitUntilIdle()
    h.controller.retry()
    await h.controller.waitUntilIdle()
    #expect(h.stream.requests.count == 1)
  }

  @Test func aReplayedEditIsHandedToTheApplierWithTheSameKey() async throws {
    let h = ControllerHarness([
      [Self.edit(id: "e1"), .event(Events.error("boom", id: "e2"))],
      [Self.edit(id: "e9"), .event(Events.complete("", id: "e10"))],
    ])
    try await h.controller.start(query: "add a cafe", useDefaultProfile: false, surface: .discover)
    await h.controller.waitUntilIdle()
    #expect(h.controller.tripTurn?.notice == .failed("boom") && h.controller.state.failureMessage == nil)
    h.controller.retry()
    await h.controller.waitUntilIdle()
    try #require(h.stream.requests.count == 2)
    let r1 = h.stream.requests[0].requestID
    #expect(h.applied.map(\.key) == [r1, r1] && h.stream.requests[1].requestID == r1)
  }

  @Test func aThrowAfterTheTurnSettledLeavesThePageAlone() async throws {
    let h = ControllerHarness([
      Self.hotelsSearch,
      [Self.edit(id: "e3"), .event(Events.error("boom", id: "e4")), .fail(APIError.network("x"))],
    ])
    try await h.controller.start(query: "hotels in Porto", useDefaultProfile: false)
    await h.controller.waitUntilIdle()
    try await h.controller.start(query: "add a cafe", sessionId: "s1", useDefaultProfile: false, surface: .results(sessionId: "s1"))
    await h.controller.waitUntilIdle()
    #expect(h.controller.state.status == .completed && h.controller.state.hotels.count == 1)
    #expect(h.controller.tripTurn?.notice == .failed("boom"))
    #expect(h.sessionReads == 0 && h.slept.isEmpty)  // never detached into a poll of the page put back
  }

  // MARK: - Without a surface

  @Test func aFailureBeforeAnyCardTakesTodaysPath() async throws {
    let h = ControllerHarness([[.fail(APIError.custom("boom"))]])
    try await h.controller.start(query: "add a cafe", useDefaultProfile: false, surface: .discover)
    await h.controller.waitUntilIdle()
    #expect(h.controller.state.status == .failed("boom") && h.controller.tripTurn?.notice == nil)
  }

  @Test func aRequestWithoutASurfaceBehavesAsToday() async throws {  // regression pin
    let h = ControllerHarness([[.event(TripEvents.proposal("p1", tripID: "t1", eventID: "e1")), .event(Events.complete("", id: "e2"))]])
    try await h.controller.start(query: "set dates", useDefaultProfile: false)
    await h.controller.waitUntilIdle()
    #expect(h.controller.tripTurn == nil)
    #expect(h.controller.state.status == .completed && h.controller.state.proposals.count == 1)
    try #require(h.stream.requests.count == 1)
    #expect(h.stream.requests[0].capabilities == [.hotelComparison])
  }
}
