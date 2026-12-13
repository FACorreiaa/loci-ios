import Foundation
import LociConnectProto
import SwiftProtobuf
import Testing

@testable import loci

/// How a trip turn recovers when its stream fails, drops or is suspended. The rule:
/// never a charged search, never a saved result overwritten.
@MainActor struct TripTurnRecoveryTests {
  private static let busyText = "Still working on your last message. Try again in a moment."
  private static let busy: [FakeChatStream.Step] = [.fail(TripStreamError.inFlight(busyText))]
  private static let drop: FakeChatStream.Step = .fail(APIError.network("x"))

  private static func edit(id: String) -> FakeChatStream.Step {
    let trip = TripEvents.trip(version: 4, stops: [("s1", "Cafe A Brasileira", 1)])
    let payload = TripEvents.payload(prior: 3, applied: 4, summary: "Added a cafe.", added: ["s1"], trip: trip)
    return .event(TripEvents.tripEdit(payload, id: id))
  }

  private static func complete(id: String) -> FakeChatStream.Step { .event(Events.complete("", id: id)) }

  /// A finished hotels search in session s1, the page a follow-up is typed on.
  private static let hotelsSearch: [FakeChatStream.Step] = [
    .event(Events.start("s1", domain: .accommodation)), .event(Events.hotels(["A"], id: "e1")), .event(Events.complete("s1", id: "e2")),
  ]

  private nonisolated static func storedSession(_ id: String) -> Loci_Chat_ChatSession {
    var itinerary = Loci_Chat_AiCityResponse()
    itinerary.sessionID = id
    itinerary.generalCityData.city = "Porto"
    var session = Loci_Chat_ChatSession()
    session.currentItinerary = itinerary
    session.updatedAt = .init(date: Date())
    return session
  }

  private nonisolated static func message(_ role: Loci_Chat_MessageRole, _ origin: Loci_Chat_MessageOrigin, at date: Date) -> Loci_Chat_ConversationMessage {
    var message = Loci_Chat_ConversationMessage()
    message.id = UUID().uuidString
    message.role = role
    message.content = "Here's Porto."
    message.origin = origin
    message.timestamp = .init(date: date)
    return message
  }

  /// The session after a search ran in it: a reply posted now. Built in the seam, so "now" is after the start.
  private nonisolated static func answeredSession(_ id: String) -> Loci_Chat_ChatSession {
    var session = storedSession(id)
    session.conversationHistory = [message(.user, .unspecified, at: Date()), message(.assistant, .reply, at: Date())]
    return session
  }

  /// A session touched now (a watch run) with no reply since long before the start.
  private nonisolated static func touchedSession(_ id: String) -> Loci_Chat_ChatSession {
    var session = storedSession(id)
    session.conversationHistory = [
      message(.assistant, .reply, at: Date().addingTimeInterval(-3600)), message(.assistant, .proactive, at: Date()),
    ]
    return session
  }

  /// What the store holds after the app was suspended mid-request.
  private static func suspended(
    session: String?, lastEventId: String?, surface: TripTurnSurface, tripOnly: Bool?
  ) -> SearchEnvelope {
    SearchEnvelope(
      sessionId: session,
      requestId: "r1",
      lastEventId: lastEventId,
      query: "add a cafe",
      startedAt: Date(),
      finished: false,
      notified: false,
      surface: surface,
      tripOnly: tripOnly
    )
  }

  /// A finished hotels page saved for s1, as `finish()` writes one.
  private static func savePage(_ store: SearchStore) throws -> Data {
    var page = SearchState()
    page.apply(Events.start("s1", domain: .accommodation))
    page.apply(Events.hotels(["A"], id: "e1"))
    store.saveResult(page)
    return try Data(contentsOf: store.directory.appending(path: "result-s1.bin"))
  }

  /// Lets the reader run up to `condition` while a `.hang` script holds it open.
  private static func yield(until condition: () -> Bool) async {
    for _ in 0..<1000 where !condition() { await Task.yield() }
  }

  @Test func theWaitsArePinned() {  // regression pin of the two constants
    #expect(SearchSessionController.inFlightWaits == [.seconds(2), .seconds(4), .seconds(8)])
    #expect(SearchSessionController.resendWaits == [.seconds(2), .seconds(4)])
  }

  // MARK: - Aborted and the edit limit

  @Test func abortedIsRetriedAtTwoFourEightThenSurfaced() async throws {  // ruling 7
    let h = ControllerHarness([Self.busy, Self.busy, Self.busy, Self.busy])
    try await h.controller.start(query: "add a cafe", useDefaultProfile: false, surface: .discover)
    await h.controller.waitUntilIdle()
    #expect(h.stream.requests.count == 4 && Set(h.stream.requests.map(\.requestID)).count == 1)
    #expect(h.stream.requests.allSatisfy { $0.resumeToken.isEmpty })
    #expect(h.slept == [.seconds(2), .seconds(4), .seconds(8)])
    #expect(h.controller.tripTurn?.notice == .inFlight(Self.busyText))
    #expect(h.controller.state.failureMessage == nil)
  }

  @Test func anAbortedRetryThatAnswersShowsTheCard() async throws {
    let h = ControllerHarness([Self.busy, [Self.edit(id: "e1"), Self.complete(id: "e2")]])
    try await h.controller.start(query: "add a cafe", useDefaultProfile: false, surface: .discover)
    await h.controller.waitUntilIdle()
    try #require(h.stream.requests.count == 2)
    #expect(h.stream.requests[1].requestID == h.stream.requests[0].requestID)
    #expect(h.controller.tripTurn?.edit?.state == .applied && h.controller.tripTurn?.notice == nil)
    #expect(h.slept == [.seconds(2)] && h.controller.state.failureMessage == nil)
  }

  @Test func theEditLimitIsANoticeAndNothingIsResent() async throws {
    let h = ControllerHarness([[.fail(TripStreamError.editLimit("limit text"))]])
    try await h.controller.start(query: "add a cafe", useDefaultProfile: false, surface: .discover)
    await h.controller.waitUntilIdle()
    #expect(h.controller.tripTurn?.notice == .editLimit("limit text"))
    #expect(h.stream.requests.count == 1 && h.slept.isEmpty)
    #expect(h.controller.state.failureMessage == nil)
  }

  @Test func theEditLimitUnderACardIsANotice() async throws {  // carry b.1
    let h = ControllerHarness([[Self.edit(id: "e1"), .fail(TripStreamError.editLimit("limit text"))]])
    try await h.controller.start(query: "add a cafe", useDefaultProfile: false, surface: .discover)
    await h.controller.waitUntilIdle()
    #expect(h.controller.tripTurn?.notice == .editLimit("limit text") && h.controller.tripTurn?.edit != nil)
    #expect(h.stream.requests.count == 1 && h.controller.state.failureMessage == nil)
  }

  @Test func aTypedCloseAfterAnErrorEventIsStillReadAsTyped() async throws {  // carry a
    // Under a card: the error event set .failed; the close says it was the edit limit.
    let card = ControllerHarness([
      [Self.edit(id: "e1"), .event(Events.error("boom", id: "e2")), .fail(TripStreamError.editLimit("limit text"))]
    ])
    try await card.controller.start(query: "add a cafe", useDefaultProfile: false, surface: .discover)
    await card.controller.waitUntilIdle()
    #expect(card.controller.tripTurn?.notice == .editLimit("limit text") && card.controller.tripTurn?.edit != nil)
    #expect(card.stream.requests.count == 1 && card.controller.state.failureMessage == nil)

    // Without a card the error event ran today's end; the limit still takes the failure off the page.
    let bare = ControllerHarness([[.event(Events.error("boom", id: "e1")), .fail(TripStreamError.editLimit("limit text"))]])
    try await bare.controller.start(query: "add a cafe", useDefaultProfile: false, surface: .discover)
    await bare.controller.waitUntilIdle()
    #expect(bare.controller.tripTurn?.notice == .editLimit("limit text"))
    #expect(bare.stream.requests.count == 1 && bare.controller.state.failureMessage == nil)

    // Aborted after the turn ended: the notice, and nothing re-sent.
    let late = ControllerHarness([[Self.edit(id: "e1"), .event(Events.error("boom", id: "e2"))] + Self.busy])
    try await late.controller.start(query: "add a cafe", useDefaultProfile: false, surface: .discover)
    await late.controller.waitUntilIdle()
    #expect(late.controller.tripTurn?.notice == .inFlight(Self.busyText))
    #expect(late.stream.requests.count == 1 && late.slept.isEmpty)
  }

  @Test func abortedAfterASearchEventIsNeverResent() async throws {  // a re-sent search is charged twice
    let h = ControllerHarness([[.event(TripEvents.progress("searching", id: "e1"))] + Self.busy])
    try await h.controller.start(query: "hotels in Porto", useDefaultProfile: false, surface: .discover)
    await h.controller.waitUntilIdle()
    #expect(h.stream.requests.count == 1 && h.slept.isEmpty)
    #expect(h.controller.tripTurn?.notice == nil && h.controller.state.status == .failed(Self.busyText))
  }

  @Test func stopDuringAWaitSendsNothing() async throws {
    let gate = ResendGate()
    let h = ControllerHarness([Self.busy, [Self.edit(id: "e1"), Self.complete(id: "e2")]], resendGate: gate)
    try await h.controller.start(query: "add a cafe", useDefaultProfile: false, surface: .discover)
    await Self.yield { !h.slept.isEmpty }
    try #require(h.slept == [.seconds(2)])
    #expect(h.controller.state.isActive)  // a pending re-send is busy
    h.controller.stop()
    await gate.open()
    await Self.yield { false }
    #expect(h.stream.requests.count == 1)
  }

  // MARK: - A drop before any answer

  @Test func aDropBeforeAnyAnswerOffersTryAgainAndSendsNothing() async throws {  // ruling 7
    let h = ControllerHarness([[Self.drop], [Self.edit(id: "e1"), Self.complete(id: "e2")]])
    try await h.controller.start(query: "add a cafe", useDefaultProfile: false, surface: .discover)
    await h.controller.waitUntilIdle()
    #expect(h.controller.tripTurn?.notice == .dropped(TripEditCopy.dropped))
    #expect(h.stream.requests.count == 1 && h.slept.isEmpty && h.controller.state.failureMessage == nil)
    h.controller.retry()
    await h.controller.waitUntilIdle()
    try #require(h.stream.requests.count == 2)
    #expect(h.stream.requests[1].requestID == h.stream.requests[0].requestID)
    #expect(h.controller.tripTurn?.edit != nil && h.controller.tripTurn?.notice == nil)
  }

  @Test func searchInsteadDroppedBeforeAnyEventIsNeverResent() async throws {  // ruling 7: a re-sent search is charged twice
    let h = ControllerHarness([[Self.edit(id: "e1"), Self.complete(id: "e2")], [Self.drop]])
    try await h.controller.start(query: "add a cafe", useDefaultProfile: false, surface: .discover)
    await h.controller.waitUntilIdle()
    h.controller.searchInstead()
    await h.controller.waitUntilIdle()
    #expect(h.stream.requests.count == 2 && h.slept.isEmpty)
    #expect(h.controller.tripTurn?.notice == .dropped(TripEditCopy.dropped) && h.controller.tripTurn?.edit != nil)
  }

  @Test func foregroundingDuringASearchInsteadWithNoEventYetSendsNothing() async throws {
    let h = ControllerHarness([[Self.edit(id: "e1"), Self.complete(id: "e2")], [.hang]])
    try await h.controller.start(query: "add a cafe", useDefaultProfile: false, surface: .discover)
    await h.controller.waitUntilIdle()
    h.controller.searchInstead()
    let stored = h.store.loadEnvelope()
    #expect(stored?.tripOnly == nil && stored?.lastEventId == nil)
    h.controller.sceneDidEnterBackground()
    h.controller.backgroundTimeExpired()
    h.controller.sceneDidBecomeActive()
    await h.controller.waitUntilIdle()
    try #require(h.stream.requests.count == 2)
    #expect(h.stream.requests[1].intent == .search)
    #expect(h.controller.tripTurn?.notice == .dropped(TripEditCopy.dropped))
    #expect(h.controller.state.failureMessage == nil && h.sessionReads == 0)
  }

  @Test func aDropBeforeAnyAnswerInASessionReadsTheSessionOnce() async throws {  // owner decision 2026-12-04
    let none = ControllerHarness([[Self.drop]])
    try await none.controller.start(query: "add a cafe", sessionId: "s1", useDefaultProfile: false, surface: .results(sessionId: "s1"))
    await none.controller.waitUntilIdle()
    #expect(none.sessionReads == 1 && none.stream.requests.count == 1 && none.slept.isEmpty)
    #expect(none.controller.tripTurn?.notice == .dropped(TripEditCopy.dropped))

    // A reply posted since the start is this request's search: it finishes.
    let found = ControllerHarness([[Self.drop]], session: { _ in Self.answeredSession("s1") })
    try await found.controller.start(query: "add a cafe", sessionId: "s1", useDefaultProfile: false, surface: .results(sessionId: "s1"))
    await found.controller.waitUntilIdle()
    #expect(found.sessionReads == 1 && found.stream.requests.count == 1)
    #expect(found.controller.state.status == .completed && found.controller.tripTurn?.notice == nil)
  }

  @Test func aTouchedSessionWithoutANewReplyIsNotTheAnswer() async throws {  // review Important 1
    let touched = Self.touchedSession("s1")
    let h = ControllerHarness([Self.hotelsSearch, [Self.drop]], session: { _ in touched })
    try await h.controller.start(query: "hotels in Porto", useDefaultProfile: false)
    await h.controller.waitUntilIdle()
    var page = h.controller.state
    page.hotelReport = Loci_Chat_HotelComparisonReport()
    h.store.saveResult(page)
    let resultURL = h.store.directory.appending(path: "result-s1.bin")
    let reportURL = h.store.directory.appending(path: "hotel-report-s1.bin")
    let saved = try Data(contentsOf: resultURL)
    try await h.controller.start(query: "add a cafe", sessionId: "s1", useDefaultProfile: false, surface: .results(sessionId: "s1"))
    await h.controller.waitUntilIdle()
    #expect(h.sessionReads == 1 && h.stream.requests.count == 2)
    #expect(h.controller.tripTurn?.notice == .dropped(TripEditCopy.dropped))
    #expect(try Data(contentsOf: resultURL) == saved && FileManager.default.fileExists(atPath: reportURL.path()))
    #expect(h.controller.state.hotels.count == 1 && h.captured.count == 1)  // the page put back; finish() did not run again
  }

  @Test func anItineraryOtherThanThePagesIsNotTheAnswerWithoutANewReply() async throws {  // final review R1
    // A handled trip turn writes no session message, so only a new reply says "ran as a search".
    let touched = Self.touchedSession("s1")  // Porto, where the page holds Lisbon
    var itinerary = Loci_Chat_StreamEvent()
    itinerary.eventID = "e1"
    itinerary.itinerary.cityResponse.generalCityData.city = "Lisbon"
    let lisbon: [FakeChatStream.Step] = [
      .event(Events.start("s1", domain: .itinerary)), .event(itinerary), .event(Events.complete("s1", id: "e2")),
    ]
    let h = ControllerHarness([lisbon, [Self.drop]], session: { _ in touched })
    try await h.controller.start(query: "3 days in Lisbon", useDefaultProfile: false)
    await h.controller.waitUntilIdle()
    try #require(h.controller.state.itinerary?.generalCityData.city == "Lisbon")
    let resultURL = h.store.directory.appending(path: "result-s1.bin")
    let saved = try Data(contentsOf: resultURL)
    try await h.controller.start(query: "add a cafe", sessionId: "s1", useDefaultProfile: false, surface: .results(sessionId: "s1"))
    await h.controller.waitUntilIdle()
    #expect(h.sessionReads == 1 && h.stream.requests.count == 2)
    #expect(h.controller.tripTurn?.notice == .dropped(TripEditCopy.dropped))
    #expect(try Data(contentsOf: resultURL) == saved)
    #expect(h.controller.state.itinerary?.generalCityData.city == "Lisbon")  // the page put back
  }

  @Test func searchInsteadDroppedInASessionPollsForItsSearch() async throws {  // review (i): Try again would charge twice
    let reads = ReadCount()
    let h = ControllerHarness(
      [[Self.edit(id: "e1"), Self.complete(id: "e2")], [Self.drop]],
      session: { _ in reads.next() > 1 ? Self.answeredSession("s1") : nil }
    )
    try await h.controller.start(query: "add a cafe", sessionId: "s1", useDefaultProfile: false, surface: .results(sessionId: "s1"))
    await h.controller.waitUntilIdle()
    h.controller.searchInstead()
    await h.controller.waitUntilIdle()
    #expect(h.sessionReads == 2 && h.slept == [.seconds(2)])  // today's poll, past its first miss
    #expect(h.controller.tripTurn?.notice == nil && h.controller.state.status == .completed)
    h.controller.retry()
    await h.controller.waitUntilIdle()
    #expect(h.stream.requests.count == 2)  // no Try again to offer
  }

  @Test func aStartDuringTheSessionReadKeepsTheNewSearch() async throws {  // pins isCurrent after the read
    let gate = ResendGate()
    let h = ControllerHarness([[Self.drop], [.hang]], session: { _ in
      await gate.wait()
      return nil
    })
    try await h.controller.start(query: "add a cafe", sessionId: "s1", useDefaultProfile: false, surface: .results(sessionId: "s1"))
    await Self.yield { h.sessionReads == 1 }
    try #require(h.sessionReads == 1)
    try await h.controller.start(query: "hotels in Lisbon", useDefaultProfile: false, surface: .discover)
    await gate.open()
    await Self.yield { false }
    try #require(h.stream.requests.count == 2)
    #expect(h.controller.state.status == .streaming && h.controller.state.query == "hotels in Lisbon")
    #expect(h.controller.tripTurn?.notice == nil && h.controller.tripTurn?.surface == .discover)
    let stored = h.store.loadEnvelope()
    #expect(stored?.requestId == h.stream.requests[1].requestID && stored?.finished == false)
    h.controller.stop()
  }

  // MARK: - A drop after trip events

  @Test func aDropAfterATripEditResendsWithTheSameIdAndNoToken() async throws {  // Review Focus 1, in a continued session
    let h = ControllerHarness([[Self.edit(id: "e1"), Self.drop], [Self.edit(id: "e9"), Self.complete(id: "e10")]])
    try await h.controller.start(query: "add a cafe", sessionId: "s1", useDefaultProfile: false, surface: .results(sessionId: "s1"))
    await h.controller.waitUntilIdle()
    try #require(h.stream.requests.count == 2)
    #expect(h.stream.requests[1].requestID == h.stream.requests[0].requestID && h.stream.requests[1].sessionID == "s1")
    #expect(h.stream.requests[1].resumeToken.isEmpty)
    #expect(h.sessionReads == 0 && h.applied.count == 2 && h.controller.tripTurn?.notice == nil)
    #expect(h.slept == [.seconds(2)])
  }

  @Test func aStreamThatEndsWithoutCompleteAfterATripEditResends() async throws {
    let h = ControllerHarness([[Self.edit(id: "e1")], [Self.edit(id: "e9"), Self.complete(id: "e10")]])
    try await h.controller.start(query: "add a cafe", useDefaultProfile: false, surface: .discover)
    await h.controller.waitUntilIdle()
    try #require(h.stream.requests.count == 2)
    #expect(h.stream.requests[1].requestID == h.stream.requests[0].requestID && h.stream.requests[1].resumeToken.isEmpty)
    #expect(h.controller.tripTurn?.edit != nil && h.controller.tripTurn?.notice == nil)
    #expect(h.controller.state.failureMessage == nil)
  }

  @Test func aDropAfterOnlyProposalsIsAnAnswer() async throws {  // ruling 10
    let h = ControllerHarness([[.event(TripEvents.proposal("p1", tripID: "t1", eventID: "e1")), Self.drop], [Self.drop], [Self.drop]])
    try await h.controller.start(query: "set dates", useDefaultProfile: false, surface: .discover)
    await h.controller.waitUntilIdle()
    #expect(h.stream.requests.count == 3 && h.slept == [.seconds(2), .seconds(4)])
    #expect(h.controller.tripTurn?.notice == nil && h.controller.tripTurn?.proposals.count == 1)
    #expect(!h.controller.state.isActive && h.controller.state.failureMessage == nil)
  }

  @Test func aContinuedSessionSearchDroppedAfterProgressResumes() async throws {  // ruling 2
    let stored = Self.storedSession("s1")
    let h = ControllerHarness([[.event(TripEvents.progress("searching", id: "e1")), Self.drop]], session: { _ in stored })
    try await h.controller.start(query: "hotels in Porto", sessionId: "s1", useDefaultProfile: false, surface: .results(sessionId: "s1"))
    await h.controller.waitUntilIdle()
    #expect(h.stream.requests.count == 1)  // never re-sent: that would be a second charged search
    #expect(h.controller.state.status == .completed && h.controller.tripTurn?.notice == nil)
  }

  // MARK: - Foreground and background

  @Test func foregroundingAfterATripEditResendsWithoutAToken() async throws {  // Review Focus 1, carry b.3 and b.5
    let envelope = Self.suspended(session: "s1", lastEventId: "e1", surface: .results(sessionId: "s1"), tripOnly: true)
    let h = ControllerHarness([[Self.edit(id: "e2"), Self.complete(id: "e3")]], envelope: envelope)
    let page = try Self.savePage(h.store)
    h.controller.sceneDidBecomeActive()
    await h.controller.waitUntilIdle()
    try #require(h.stream.requests.count == 1)
    #expect(h.stream.requests[0].resumeToken.isEmpty && h.stream.requests[0].requestID == "r1")
    #expect(h.stream.requests[0].sessionID == "s1" && h.stream.requests[0].capabilities.contains(.tripEdit))
    #expect(h.controller.tripTurn?.edit != nil && h.controller.tripTurn?.surface == .results(sessionId: "s1"))
    #expect(try Data(contentsOf: h.store.directory.appending(path: "result-s1.bin")) == page)
    #expect(h.sessionReads == 0 && h.notified.isEmpty && h.captured.isEmpty)
  }

  @Test func foregroundingAfterADiscoverEditResendsWithoutAToken() async throws {
    let envelope = Self.suspended(session: nil, lastEventId: "e1", surface: .discover, tripOnly: true)
    let h = ControllerHarness([[Self.edit(id: "e2"), Self.complete(id: "e3")]], envelope: envelope)
    h.controller.sceneDidBecomeActive()
    await h.controller.waitUntilIdle()
    try #require(h.stream.requests.count == 1)
    #expect(h.stream.requests[0].resumeToken.isEmpty && h.stream.requests[0].requestID == "r1")
    #expect(h.controller.tripTurn?.edit != nil && h.controller.state.failureMessage == nil)
  }

  @Test func foregroundingMidTurnResendsTheSameRequest() async throws {  // carry b.3 on a live turn
    let h = ControllerHarness([Self.hotelsSearch, [Self.edit(id: "e3"), .hang], [Self.edit(id: "e9"), Self.complete(id: "e10")]])
    try await h.controller.start(query: "hotels in Porto", useDefaultProfile: false)
    await h.controller.waitUntilIdle()
    let resultURL = h.store.directory.appending(path: "result-s1.bin")
    let page = try Data(contentsOf: resultURL)
    try await h.controller.start(query: "add a cafe", sessionId: "s1", useDefaultProfile: false, surface: .results(sessionId: "s1"))
    await Self.yield { h.controller.tripTurn?.edit != nil }
    try #require(h.store.loadEnvelope()?.tripOnly == true && h.store.loadEnvelope()?.lastEventId == "e3")
    h.controller.sceneDidEnterBackground()
    h.controller.backgroundTimeExpired()
    h.controller.sceneDidBecomeActive()
    await h.controller.waitUntilIdle()
    try #require(h.stream.requests.count == 3)
    #expect(h.stream.requests[2].requestID == h.stream.requests[1].requestID && h.stream.requests[2].resumeToken.isEmpty)
    #expect(h.stream.requests[2].sessionID == "s1")
    #expect(try Data(contentsOf: resultURL) == page)
    #expect(h.controller.state.hotels.count == 1 && h.controller.state.status == .completed)  // the page put back
    #expect(h.applied.count == 2 && h.sessionReads == 0)
  }

  @Test func aReturnMoreThanTenMinutesLaterOffersTryAgainAndSendsNothing() async throws {  // final review I2, Task 7 M2
    let envelope = Self.suspended(session: "s1", lastEventId: "e1", surface: .results(sessionId: "s1"), tripOnly: true)
    let h = ControllerHarness([[Self.edit(id: "e2"), Self.complete(id: "e3")]], envelope: envelope)
    h.advance(11 * 60)
    h.controller.sceneDidBecomeActive()
    await h.controller.waitUntilIdle()
    // Past 48 hours the server would route the words afresh: applied again, and charged.
    #expect(h.stream.requests.isEmpty && h.sessionReads == 0)
    #expect(h.controller.tripTurn?.notice == .dropped(TripEditCopy.dropped) && h.controller.state.failureMessage == nil)
    #expect(h.store.loadEnvelope() == nil && h.applied.isEmpty)
    h.controller.retry()
    await h.controller.waitUntilIdle()
    try #require(h.stream.requests.count == 1)
    #expect(h.stream.requests[0].requestID == "r1" && h.stream.requests[0].resumeToken.isEmpty)
    #expect(h.controller.tripTurn?.edit != nil)
  }

  @Test func aReturnWithinTenMinutesStillResends() async throws {  // regression pin: the other side of I2's limit
    let envelope = Self.suspended(session: "s1", lastEventId: "e1", surface: .results(sessionId: "s1"), tripOnly: true)
    let h = ControllerHarness([[Self.edit(id: "e2"), Self.complete(id: "e3")]], envelope: envelope)
    h.advance(9 * 60)
    h.controller.sceneDidBecomeActive()
    await h.controller.waitUntilIdle()
    try #require(h.stream.requests.count == 1)
    #expect(h.stream.requests[0].requestID == "r1" && h.stream.requests[0].resumeToken.isEmpty)
    #expect(h.controller.tripTurn?.edit != nil && h.controller.tripTurn?.notice == nil)
  }

  @Test func aLateReturnUnderACardSettlesOnTheCard() async throws {  // I2, the app kept in memory
    let h = ControllerHarness([[Self.edit(id: "e1"), .hang], [Self.edit(id: "e9"), Self.complete(id: "e10")]])
    try await h.controller.start(query: "add a cafe", useDefaultProfile: false, surface: .discover)
    await Self.yield { h.controller.tripTurn?.edit != nil }
    try #require(h.store.loadEnvelope()?.tripOnly == true)
    h.controller.sceneDidEnterBackground()
    h.controller.backgroundTimeExpired()
    h.advance(11 * 60)
    h.controller.sceneDidBecomeActive()
    await h.controller.waitUntilIdle()
    // The card on screen is the answer, as when the re-sends run out: no "dropped before Loci answered".
    #expect(h.stream.requests.count == 1 && h.applied.count == 1)
    #expect(h.controller.tripTurn?.edit?.state == .applied && h.controller.tripTurn?.notice == nil)
    #expect(!h.controller.state.isActive && h.store.loadEnvelope() == nil)
  }

  @Test func aRelaunchBeforeAnyEventOffersTryAgain() async throws {  // carry b.5, before today's no-session guard
    let envelope = Self.suspended(session: nil, lastEventId: nil, surface: .discover, tripOnly: nil)
    let h = ControllerHarness([[Self.edit(id: "e1"), Self.complete(id: "e2")]], envelope: envelope)
    h.controller.sceneDidBecomeActive()
    await h.controller.waitUntilIdle()
    #expect(h.stream.requests.isEmpty && h.sessionReads == 0)
    #expect(h.controller.tripTurn?.notice == .dropped(TripEditCopy.dropped) && h.controller.state.failureMessage == nil)
    #expect(h.store.loadEnvelope() == nil)
    h.controller.retry()
    await h.controller.waitUntilIdle()
    try #require(h.stream.requests.count == 1)
    #expect(h.stream.requests[0].requestID == "r1" && h.controller.tripTurn?.edit != nil)
  }

  @Test func foregroundingAfterASearchEventStillResumes() async throws {  // ruling 2
    let envelope = Self.suspended(session: "s1", lastEventId: "e2", surface: .discover, tripOnly: false)
    let h = ControllerHarness([[.event(Events.complete("s1", id: "e3"))]], envelope: envelope)
    h.controller.sceneDidBecomeActive()
    await h.controller.waitUntilIdle()
    try #require(h.stream.requests.count == 1)
    #expect(h.stream.requests[0].resumeToken == "e2" && h.stream.requests[0].requestID == "r1")
    #expect(h.controller.state.status == .completed)
  }

  @Test func aBackgroundRefreshLeavesATripTurnAlone() async throws {  // carry b.4
    let stored = Self.storedSession("s1")
    let edited = Self.suspended(session: "s1", lastEventId: "e1", surface: .results(sessionId: "s1"), tripOnly: true)
    let h = ControllerHarness([], envelope: edited, session: { _ in stored })
    #expect(await h.controller.reconcileInBackground())
    #expect(h.notified.isEmpty && h.sessionReads == 0 && h.controller.state.failureMessage == nil)
    let kept = h.store.loadEnvelope()
    #expect(kept?.requestId == "r1" && kept?.tripOnly == true && kept?.lastEventId == "e1" && kept?.finished == false)

    let nothingYet = Self.suspended(session: "s1", lastEventId: nil, surface: .results(sessionId: "s1"), tripOnly: nil)
    let quiet = ControllerHarness([], envelope: nothingYet, session: { _ in stored })
    #expect(await quiet.controller.reconcileInBackground())
    #expect(quiet.notified.isEmpty && quiet.sessionReads == 0)
    #expect(quiet.store.loadEnvelope()?.requestId == "r1" && quiet.store.loadEnvelope()?.finished == false)
  }

  // MARK: - Without a surface

  @Test func withoutASurfaceAbortedIsTodaysFailure() async throws {  // regression pin
    let h = ControllerHarness([[.fail(APIError.conflict("x"))]])
    try await h.controller.start(query: "add a cafe", useDefaultProfile: false)
    await h.controller.waitUntilIdle()
    #expect(h.controller.state.status == .failed("x"))
    #expect(h.stream.requests.count == 1 && h.slept.isEmpty)
  }
}

/// Counts the session seam's calls; it runs off the main actor.
private final class ReadCount: @unchecked Sendable {
  private let lock = NSLock()
  private var count = 0

  func next() -> Int {
    lock.lock()
    defer { lock.unlock() }
    count += 1
    return count
  }
}
