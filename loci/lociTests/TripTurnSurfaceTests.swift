import Connect
import Foundation
import LociConnectProto
import Testing

@testable import loci

/// Where a trip turn is drawn, and what a results page keeps while a turn typed on it stops or fails.
@MainActor struct TripTurnSurfaceTests {
  private static func appliedTurn(_ surface: TripTurnSurface, text: String = "add a cafe") -> TripTurn {
    var turn = TripTurn(requestId: "r1", text: text, surface: surface)
    turn.fold(TripEvents.tripEdit(TripEvents.payload(prior: 3, applied: 4), id: "e1"))
    return turn
  }

  private static func proposal(_ id: String) -> Loci_Chat_ActionProposal {
    var proposal = Loci_Chat_ActionProposal()
    proposal.id = id
    proposal.tripID = "t1"
    return proposal
  }

  /// A finished hotels search in session s1, the page a follow-up is typed on.
  private static let hotelsSearch: [FakeChatStream.Step] = [
    .event(Events.start("s1", domain: .accommodation)), .event(Events.hotels(["A"], id: "e1")), .event(Events.complete("s1", id: "e2")),
  ]

  private static func candidate(_ id: String, _ title: String) -> Loci_Chat_TripCandidate {
    var candidate = Loci_Chat_TripCandidate()
    candidate.tripID = id
    candidate.title = title
    candidate.cityName = title
    candidate.dayCount = 2
    return candidate
  }

  /// "Which trip do you mean?", answered by the server and settled.
  private static let pickTurn: [FakeChatStream.Step] = [
    .event(TripEvents.tripPick([candidate("t1", "Lisbon"), candidate("t2", "Porto")], id: "p1")), .event(Events.complete("", id: "p2")),
  ]

  /// Lets the reader run up to `condition` while a `.hang` script holds it open.
  private static func yield(until condition: () -> Bool) async {
    for _ in 0..<1000 where !condition() { await Task.yield() }
  }

  // MARK: - Which surface draws the turn

  @Test func aPanelShowsOnlyItsOwnSurfacesTurn() {  // Review Focus 3
    let turn = Self.appliedTurn(.discover)
    #expect(TripTurnCards.turn(turn, for: .discover) != nil)
    #expect(TripTurnCards.turn(turn, for: .assistant) == nil)
    #expect(TripTurnCards.turn(turn, for: .planner(tripId: "t1")) == nil)
  }

  @Test func anEmptyTurnShowsNothing() {
    let turn = TripTurn(requestId: "r1", text: "add a cafe", surface: .discover)
    #expect(TripTurnCards.turn(turn, for: .discover) == nil)
    #expect(TripTurnCards.turn(nil, for: .discover) == nil)
  }

  @Test func theResultsPageShowsItsOwnSessionsTurn() {  // Review Focus 2
    let turn = Self.appliedTurn(.results(sessionId: "s1"))
    #expect(TripTurnCards.turn(turn, for: .results(sessionId: "s1")) != nil)
    #expect(TripTurnCards.turn(turn, for: .results(sessionId: "s2")) == nil)
  }

  @Test func aComposerWithASessionIsAResultsSurface() {
    #expect(SearchComposer.surface(sessionId: "s1", tripSurface: .discover) == .results(sessionId: "s1"))
    #expect(SearchComposer.surface(sessionId: nil, tripSurface: .assistant) == .assistant)
    #expect(SearchComposer.surface(sessionId: nil, tripSurface: .discover) == .discover)
  }

  // MARK: - The typed words (owner decision, 2026-12-04)

  @Test func aResultsPageShowsTheTypedWordsAboveTheCard() {
    let turn = Self.appliedTurn(.results(sessionId: "s1"), text: "add a cafe to day 2")
    // The page is back on its itinerary.
    #expect(TripTurnCards.typedText(turn, pageQuery: "3 days in Lisbon") == "add a cafe to day 2")
    // In flight, or searched instead: the transcript shows it.
    #expect(TripTurnCards.typedText(turn, pageQuery: " add a cafe to day 2\n") == nil)
    #expect(TripTurnCards.typedText(turn, pageQuery: nil) == nil)
  }

  @Test func aPanelAndThePlannerShowNoTypedBubble() {
    for surface: TripTurnSurface in [.discover, .assistant, .planner(tripId: "t1")] {
      #expect(TripTurnCards.typedText(Self.appliedTurn(surface), pageQuery: "anything") == nil)
    }
  }

  // MARK: - Proposals

  @Test func theReportsOwnProposalIsNotDrawnTwice() {
    var turn = TripTurn(requestId: "r1", text: "find a hotel", surface: .assistant)
    turn.fold(TripEvents.proposal("p1", tripID: "t1", eventID: "e1"))
    turn.fold(TripEvents.proposal("p2", tripID: "t1", eventID: "e2"))
    turn.fold(TripEvents.proposal("p3", tripID: "t1", eventID: "e3"))
    #expect(TripTurnCards.proposals(turn, stayProposalID: "p1").map(\.id) == ["p2", "p3"])
    #expect(TripTurnCards.proposals(turn, stayProposalID: "p2").map(\.id) == ["p1", "p3"])
    #expect(TripTurnCards.proposals(turn, stayProposalID: nil).map(\.id) == ["p1", "p2", "p3"])
  }

  @Test func aTappedProposalLeavesUnlessItIsAReplacedPlan() {
    var replan = Self.proposal("p1")
    replan.action.replacePlan = Loci_Chat_ReplacePlanAction()
    let stop = Self.proposal("p2")
    #expect(TripTurnCards.showsProposal(stop, state: .ready))
    #expect(TripTurnCards.showsProposal(stop, state: .failed("x")))
    #expect(!TripTurnCards.showsProposal(stop, state: .dismissed))
    #expect(!TripTurnCards.showsProposal(stop, state: .applied))
    #expect(TripTurnCards.showsProposal(replan, state: .applied))  // "Plan replaced."
    #expect(!TripTurnCards.showsProposal(replan, state: .dismissed))
  }

  // MARK: - The planner sheet

  @Test func thePlannerOwnsItsSurfaceAndItsTrip() {
    // After Search instead cleared the trip id.
    #expect(TripPlannerSheet.isOurs(surface: .planner(tripId: "t1"), runningTripId: nil, tripId: "t1"))
    #expect(!TripPlannerSheet.isOurs(surface: .planner(tripId: "t2"), runningTripId: "t1", tripId: "t1"))
    #expect(!TripPlannerSheet.isOurs(surface: .discover, runningTripId: nil, tripId: "t1"))
    // A Discover pick of this trip.
    #expect(!TripPlannerSheet.isOurs(surface: .discover, runningTripId: "t1", tripId: "t1"))
    #expect(TripPlannerSheet.isOurs(surface: nil, runningTripId: "t1", tripId: "t1"))
    #expect(!TripPlannerSheet.isOurs(surface: nil, runningTripId: "t2", tripId: "t1"))
  }

  @Test func thePlannerOpensOnlyAnotherTrip() {  // carry 4 (F14): its own trip sits under the sheet
    #expect(!TripPlannerSheet.opensAnotherTrip("t1", from: "t1"))
    #expect(TripPlannerSheet.opensAnotherTrip("t2", from: "t1"))
  }

  @Test func thePlannerAdoptsAnAppliedEditOfItsOwnTrip() {
    let trip = TripEvents.trip(version: 4, stops: [("s1", "Cafe A Brasileira", 1)])
    let applied = TripEvents.payload(prior: 3, applied: 4, summary: "Added a cafe.", added: ["s1"], trip: trip)
    let appliedOnT1 = TripEditModel(applied, message: "", key: "r1")
    let unchangedOnT1 = TripEditModel(TripEvents.payload(prior: 4, applied: 4, summary: "Already there.", trip: trip), message: "", key: "r1")
    #expect(TripPlannerSheet.adopts(appliedOnT1, tripId: "t1")?.version == 4)
    #expect(TripPlannerSheet.adopts(appliedOnT1, tripId: "t2") == nil)
    #expect(TripPlannerSheet.adopts(unchangedOnT1, tripId: "t1") == nil)
    #expect(TripPlannerSheet.adopts(nil, tripId: "t1") == nil)
  }

  // MARK: - The composer's wait for a start

  @Test func searchInsteadFromAPanelStillNavigates() {  // Review Focus 5
    var waiting = SearchComposer.awaitsStart(false, after: .sent)
    #expect(waiting)
    waiting = SearchComposer.awaitsStart(waiting, after: .stoppedStreaming)  // the handled turn ended
    #expect(!waiting)  // a later, unrelated startedLink pushes nothing
    waiting = SearchComposer.awaitsStart(waiting, after: .searchInstead)
    #expect(waiting)  // the search's start pushes its page
    #expect(!SearchComposer.awaitsStart(waiting, after: .started))  // once
    #expect(!SearchComposer.awaitsStart(true, after: .failedToStart))
  }

  @Test func tryAgainFromAPanelWaitsForItsStart() async throws {  // Review Focus 5, through Try again
    let h = ControllerHarness([[.fail(APIError.network("offline"))], [.hang]])
    try await h.controller.start(query: "add a cafe", useDefaultProfile: false, surface: .discover)
    await h.controller.waitUntilIdle()
    try #require(h.controller.tripTurn?.notice == .dropped(TripEditCopy.dropped))
    let waiting = SearchComposer.awaitsStart(true, after: .stoppedStreaming)  // the dropped turn ended
    var wasActive = h.controller.state.isActive
    h.controller.retry()
    // The re-send may be answered as a search: the composer waits for its start again.
    #expect(TripTurnCards.sent(wasActive: wasActive, isActive: h.controller.state.isActive))
    #expect(SearchComposer.awaitsStart(waiting, after: .searchInstead))
    wasActive = h.controller.state.isActive
    h.controller.retry()  // busy: nothing sent, nothing to wait for
    #expect(!TripTurnCards.sent(wasActive: wasActive, isActive: h.controller.state.isActive))
    #expect(h.stream.requests.count == 2)
    h.controller.stop()
  }

  // MARK: - Stop and failure on a results page (Task 8 carried items 1 and 2)

  @Test func stoppingAFollowUpTurnPutsThePageBack() async throws {  // carry 1
    let h = ControllerHarness([Self.hotelsSearch, [.hang]])
    try await h.controller.start(query: "hotels in Porto", useDefaultProfile: false)
    await h.controller.waitUntilIdle()
    try await h.controller.start(query: "add a cafe", sessionId: "s1", useDefaultProfile: false, surface: .results(sessionId: "s1"))
    #expect(h.controller.state.isActive)
    h.controller.stop()
    #expect(h.controller.state.status == .completed)  // never .failed("Stopped."), whose rail re-runs the words as a search
    #expect(h.controller.state.hotels.count == 1 && h.controller.state.query == "hotels in Porto")
    // Nothing was applied: Try again re-sends it (ruling 2026-12-09).
    #expect(h.controller.tripTurn?.notice == .failed(TripEditCopy.stopped))
    #expect(h.store.loadEnvelope() == nil)
  }

  @Test func stoppingATurnOnARestoredPageLetsThePageFallBack() async throws {  // carry 1, Review Focus 2
    let h = ControllerHarness([[.hang]])
    try await h.controller.start(query: "add a cafe", sessionId: "s9", useDefaultProfile: false, surface: .results(sessionId: "s9"))
    h.controller.stop()
    #expect(h.controller.state.sessionId == nil)  // the page's own restored copy shows again
    #expect(h.controller.state.status == .idle)
  }

  @Test func stoppingAfterASearchEventIsTodaysStop() async throws {  // carry 1, the other side
    let h = ControllerHarness([Self.hotelsSearch, [.event(TripEvents.progress("searching", id: "e3")), .hang]])
    try await h.controller.start(query: "hotels in Porto", useDefaultProfile: false)
    await h.controller.waitUntilIdle()
    try await h.controller.start(query: "hotels in Lisbon", sessionId: "s1", useDefaultProfile: false, surface: .results(sessionId: "s1"))
    await Self.yield { h.controller.state.progressStage != nil }
    try #require(h.controller.state.progressStage == "searching")
    h.controller.stop()
    #expect(h.controller.state.status == .failed(SearchState.stoppedMessage))
  }

  @Test func stoppingADiscoverTurnIsTodaysStop() async throws {  // regression pin: results pages only
    let h = ControllerHarness([[.hang]])
    try await h.controller.start(query: "add a cafe", useDefaultProfile: false, surface: .discover)
    h.controller.stop()
    #expect(h.controller.state.status == .failed(SearchState.stoppedMessage))
  }

  @Test func stoppingARequestWithoutASurfaceIsTodaysStop() async throws {  // regression pin
    let h = ControllerHarness([[.hang]])
    try await h.controller.start(query: "add a cafe", sessionId: "s9", useDefaultProfile: false)
    h.controller.stop()
    #expect(h.controller.state.status == .failed(SearchState.stoppedMessage) && h.controller.state.sessionId == "s9")
  }

  @Test func aThrownFailureBeforeAnyEventOnAResultsPageIsTheTurnsNotice() async throws {  // carry 2
    let h = ControllerHarness([Self.hotelsSearch, [.fail(APIError.custom("boom"))]])
    try await h.controller.start(query: "hotels in Porto", useDefaultProfile: false)
    await h.controller.waitUntilIdle()
    let resultURL = h.store.directory.appending(path: "result-s1.bin")
    let before = try Data(contentsOf: resultURL)
    let notified = h.notified.count  // the hotels search's own, posted while nobody was viewing it
    try await h.controller.start(query: "add a cafe", sessionId: "s1", useDefaultProfile: false, surface: .results(sessionId: "s1"))
    await h.controller.waitUntilIdle()
    #expect(h.controller.tripTurn?.notice == .failed("boom"))
    #expect(h.controller.state.status == .completed && h.controller.state.hotels.count == 1)
    #expect(try Data(contentsOf: resultURL) == before)
    #expect(h.notified.count == notified && h.sessionReads == 0)
  }

  @Test func anErrorEventBeforeAnyCardOnARestoredPageIsTheTurnsNotice() async throws {  // carry 2, the event form
    let h = ControllerHarness([[.event(Events.error("boom", id: "e1"))]])
    try await h.controller.start(query: "add a cafe", sessionId: "s9", useDefaultProfile: false, surface: .results(sessionId: "s9"))
    await h.controller.waitUntilIdle()
    #expect(h.controller.tripTurn?.notice == .failed("boom"))
    #expect(h.controller.state.sessionId == nil && h.controller.state.status == .idle)
    #expect(h.notified.isEmpty)
  }

  @Test func aFailedSearchInsteadUnderTheCardKeepsTheCard() async throws {  // regression pin (Task 6)
    let h = ControllerHarness([
      Self.hotelsSearch,
      [.event(TripEvents.tripEdit(TripEvents.payload(prior: 3, applied: 4, summary: "Added."), id: "e3")), .event(Events.complete("", id: "e4"))],
      [.fail(APIError.custom("boom"))],
    ])
    try await h.controller.start(query: "hotels in Porto", useDefaultProfile: false)
    await h.controller.waitUntilIdle()
    try await h.controller.start(query: "add a cafe", sessionId: "s1", useDefaultProfile: false, surface: .results(sessionId: "s1"))
    await h.controller.waitUntilIdle()
    #expect(h.controller.searchInstead())
    await h.controller.waitUntilIdle()
    // Under the edit card a failure was already the turn's (Task 6); the card stays.
    #expect(h.controller.tripTurn?.notice == .failed("boom") && h.controller.tripTurn?.edit != nil)
  }

  // MARK: - Stop during a pick (review I1, ruling 2026-12-09)

  /// Stop leaves the rows held (the server may already have applied the pick, ruling 6) and offers Try again.
  private static func expectStoppedPickRetriesTheSameRequest(_ h: ControllerHarness, picked: Int) throws {
    #expect(h.controller.tripTurn?.notice == .failed(TripEditCopy.stopped))
    #expect(h.controller.tripTurn?.pickedTripID == "t2")
    #expect(TripPickCardView.rowsDisabled(isBusy: h.controller.state.isActive, pickedTripID: h.controller.tripTurn?.pickedTripID))
    h.controller.retry()
    try #require(h.stream.requests.count == picked + 2)
    let pick = h.stream.requests[picked]
    let again = h.stream.requests[picked + 1]
    #expect(again.requestID == pick.requestID && again.tripID == "t2" && again.resumeToken.isEmpty)
    h.controller.stop()
  }

  @Test func stoppingAPickOnAResultsPageHoldsTheRowsAndOffersTryAgain() async throws {
    let h = ControllerHarness([Self.hotelsSearch, Self.pickTurn, [.hang], [.hang]])
    try await h.controller.start(query: "hotels in Porto", useDefaultProfile: false)
    await h.controller.waitUntilIdle()
    try await h.controller.start(query: "add a cafe", sessionId: "s1", useDefaultProfile: false, surface: .results(sessionId: "s1"))
    await h.controller.waitUntilIdle()
    h.controller.pick(tripID: "t2")
    h.controller.stop()
    #expect(h.controller.state.status == .completed && h.controller.state.hotels.count == 1)  // the page is put back
    try Self.expectStoppedPickRetriesTheSameRequest(h, picked: 2)
  }

  @Test func stoppingAPickOnAPanelHoldsTheRowsAndOffersTryAgain() async throws {
    let h = ControllerHarness([Self.pickTurn, [.hang], [.hang]])
    try await h.controller.start(query: "add a cafe", useDefaultProfile: false, surface: .discover)
    await h.controller.waitUntilIdle()
    h.controller.pick(tripID: "t2")
    h.controller.stop()
    try Self.expectStoppedPickRetriesTheSameRequest(h, picked: 1)
  }

  @Test func stoppingAfterAnAppliedEditAddsNoNotice() async throws {  // nothing to try again: the card and Undo stand
    let edit = TripEvents.tripEdit(TripEvents.payload(prior: 3, applied: 4, summary: "Added."), id: "e1")
    let h = ControllerHarness([[.event(edit), .hang]])
    try await h.controller.start(query: "add a cafe", useDefaultProfile: false, surface: .discover)
    await Self.yield { h.controller.tripTurn?.edit != nil }
    try #require(h.controller.tripTurn?.edit?.state == .applied)
    h.controller.stop()
    #expect(h.controller.tripTurn?.notice == nil)
  }

  // MARK: - The search quota (review I3, ruling 2026-12-09)

  @Test func theSearchQuotaIsReadFromTheCodeAndTheHeader() {
    let wire = ConnectError(code: .resourceExhausted, message: "m", exception: nil, details: [], metadata: [:])
    let free = ["x-loci-quota-reason": ["free_daily_limit"]]
    let fair = ["x-loci-quota-reason": ["fair_use"]]
    #expect(
      ChatStreamClient.streamError(code: .resourceExhausted, error: wire, trailers: free, capable: true) as? SearchLimitError
        == SearchLimitError(message: "You've used today's 10 free searches. They reset at midnight UTC."))
    #expect(ChatStreamClient.streamError(code: .resourceExhausted, error: wire, trailers: fair, capable: true) is SearchLimitError)
    // Without the capability, or without a search reason, it is what it was.
    #expect(ChatStreamClient.streamError(code: .resourceExhausted, error: wire, trailers: free, capable: false) is APIError)
    #expect(ChatStreamClient.streamError(code: .resourceExhausted, error: wire, trailers: nil, capable: true) as? APIError == .custom("m"))
  }

  @Test func aFollowUpOverTheSearchQuotaKeepsTodaysQuotaFailure() async throws {
    let limit = SearchLimitError(message: "You've used today's 10 free searches. They reset at midnight UTC.")
    let h = ControllerHarness([Self.hotelsSearch, [.fail(limit)]])
    try await h.controller.start(query: "hotels in Porto", useDefaultProfile: false)
    await h.controller.waitUntilIdle()
    try await h.controller.start(query: "hotels in Lisbon", sessionId: "s1", useDefaultProfile: false, surface: .results(sessionId: "s1"))
    await h.controller.waitUntilIdle()
    // Not a turn notice, whose Try again and Search instead would hit the limit again: the page's
    // FailureRail shows it, with "See Pro plans".
    #expect(h.controller.tripTurn?.notice == nil)
    #expect(h.controller.state.status == .failed(limit.message))
  }

  // MARK: - The search quota away from a results page's rail (re-review, ruling 2026-12-09)

  private static let quota = SearchLimitError(message: "You've used today's 10 free searches. They reset at midnight UTC.")

  @Test func theSearchQuotaOnAPanelIsALimitNoticeWithThePlans() async throws {
    let h = ControllerHarness([[.fail(Self.quota)]])
    try await h.controller.start(query: "add a cafe", useDefaultProfile: false, surface: .discover)
    await h.controller.waitUntilIdle()
    // Nothing on a panel draws a failed search state, so the turn shows it.
    let notice = try #require(h.controller.tripTurn?.notice)
    #expect(notice == .searchLimit(Self.quota.message))
    // The plans only: Try again and Search instead would hit the limit again.
    #expect(TripNoticeLayout(notice, offersSearch: true).buttons == [.plans])
    #expect(TripTurnCards.turn(h.controller.tripTurn, for: .discover) != nil)
    #expect(!h.controller.state.isActive)
  }

  @Test func theSearchQuotaOnAPicksResendFreesTheRows() async throws {
    let h = ControllerHarness([Self.pickTurn, [.fail(Self.quota)]])
    try await h.controller.start(query: "add a cafe", useDefaultProfile: false, surface: .discover)
    await h.controller.waitUntilIdle()
    h.controller.pick(tripID: "t2")
    await h.controller.waitUntilIdle()
    #expect(h.controller.tripTurn?.notice == .searchLimit(Self.quota.message))
    #expect(h.controller.tripTurn?.pickedTripID == nil)  // nothing was applied: another row may be tried
    #expect(!TripPickCardView.rowsDisabled(isBusy: h.controller.state.isActive, pickedTripID: h.controller.tripTurn?.pickedTripID))
  }

  @Test func theSearchQuotaUnderACardOnAResultsPageIsTheNotice() async throws {  // the rail would replace the card
    let h = ControllerHarness([Self.hotelsSearch, Self.pickTurn, [.fail(Self.quota)]])
    try await h.controller.start(query: "hotels in Porto", useDefaultProfile: false)
    await h.controller.waitUntilIdle()
    try await h.controller.start(query: "add a cafe", sessionId: "s1", useDefaultProfile: false, surface: .results(sessionId: "s1"))
    await h.controller.waitUntilIdle()
    h.controller.pick(tripID: "t2")
    await h.controller.waitUntilIdle()
    #expect(h.controller.tripTurn?.notice == .searchLimit(Self.quota.message))
    #expect(h.controller.state.status == .completed && h.controller.state.hotels.count == 1)
  }

  // MARK: - The page a follow-up was typed on, while it runs (Task 13)

  @Test func aResultsTurnInFlightShowsBeforeItsFirstCard() {
    let page = TripTurnSurface.results(sessionId: "s1")
    let running = TripTurn(requestId: "r1", text: "add a cafe", surface: page)
    #expect(TripTurnCards.turn(running, for: page) == nil)  // nothing to show yet
    #expect(TripTurnCards.inFlight(running, for: page, holdsPage: true) == running)
    #expect(TripTurnCards.inFlight(running, for: .results(sessionId: "s2"), holdsPage: true) == nil)
    #expect(TripTurnCards.inFlight(running, for: page, holdsPage: false) == nil)  // a search, or nothing running
    #expect(TripTurnCards.inFlight(nil, for: page, holdsPage: true) == nil)
    // Once the first card lands, `turn(_:for:)` draws it instead.
    let carded = Self.appliedTurn(page)
    #expect(TripTurnCards.inFlight(carded, for: page, holdsPage: true) == nil)
    #expect(TripTurnCards.turn(carded, for: page) == carded)
    // A panel and the planner draw nothing in flight: the composer shows its own Stop.
    for surface in [TripTurnSurface.discover, .assistant, .planner(tripId: "t1")] {
      let turn = TripTurn(requestId: "r1", text: "add a cafe", surface: surface)
      #expect(TripTurnCards.inFlight(turn, for: surface, holdsPage: true) == nil)
    }
  }

  @Test func aFollowUpHoldsThePageItWasTypedOn() async throws {  // Review Focus 2
    let h = ControllerHarness([Self.hotelsSearch, [.hang]])
    try await h.controller.start(query: "hotels in Porto", useDefaultProfile: false)
    await h.controller.waitUntilIdle()
    #expect(!h.controller.holdsPage)
    try await h.controller.start(query: "add a cafe", sessionId: "s1", useDefaultProfile: false, surface: .results(sessionId: "s1"))
    #expect(h.controller.holdsPage)
    #expect(h.controller.heldPage?.hotels.count == 1 && h.controller.heldPage?.query == "hotels in Porto")
    h.controller.stop()
    #expect(!h.controller.holdsPage)
  }

  @Test func aFollowUpOnARestoredPageHoldsNoCopyOfIt() async throws {
    let h = ControllerHarness([[.hang]])
    try await h.controller.start(query: "add a cafe", sessionId: "s9", useDefaultProfile: false, surface: .results(sessionId: "s9"))
    #expect(h.controller.holdsPage && h.controller.heldPage == nil)  // the page falls back to its own copy
    h.controller.stop()
  }

  @Test func aFollowUpAnsweredAsASearchHoldsNothing() async throws {
    let h = ControllerHarness([Self.hotelsSearch, [.event(TripEvents.progress("searching", id: "e3")), .hang]])
    try await h.controller.start(query: "hotels in Porto", useDefaultProfile: false)
    await h.controller.waitUntilIdle()
    try await h.controller.start(query: "hotels in Lisbon", sessionId: "s1", useDefaultProfile: false, surface: .results(sessionId: "s1"))
    await Self.yield { h.controller.state.progressStage != nil }
    #expect(!h.controller.holdsPage)  // the page shows the search as it streams, as today
    h.controller.stop()
  }

  @Test func aHeldPageShowsWhileItsTurnRunsAndNeverNothing() {
    var live = SearchState()
    live.sessionId = "s1"
    live.status = .streaming
    var held = SearchState()
    held.sessionId = "s1"
    held.query = "hotels in Porto"
    var restored = SearchState()
    restored.sessionId = "s1"
    restored.query = "restored from disk"
    func shown(holds: Bool, held: SearchState?, restored: SearchState?, sessionId: String = "s1") -> SearchState? {
      SearchResultsView.shownState(live: live, sessionId: sessionId, holdsPage: holds, heldPage: held, restored: restored, isRerunPending: false)
    }
    #expect(shown(holds: true, held: held, restored: restored) == held)
    #expect(shown(holds: true, held: nil, restored: restored) == restored)
    // Neither kept: the live state, never nil, whose "Search not found" offers a charged re-run.
    #expect(shown(holds: true, held: nil, restored: nil) == live)
    #expect(shown(holds: false, held: held, restored: restored) == live)  // a search streams on its page, as today
    var other = SearchState()
    other.sessionId = "s2"
    #expect(shown(holds: true, held: held, restored: other, sessionId: "s2") == other)  // another page keeps its own
  }

  @Test func aFollowUpTheCardsAnsweredIsNotCelebrated() {
    let page = TripTurnSurface.results(sessionId: "s1")
    let handled = Self.appliedTurn(page)
    // The page put back reads `.completed`: nothing was found, so no "found N places".
    #expect(SearchResultsView.flashStatus(.completed, turn: handled, sessionId: "s1") == nil)
    // A follow-up answered as a search celebrates, as today.
    var searched = TripTurn(requestId: "r2", text: "hotels in Lisbon", surface: page)
    searched.fold(TripEvents.progress("searching", id: "e1"))
    #expect(SearchResultsView.flashStatus(.completed, turn: searched, sessionId: "s1") == .completed)
    // Another page's turn, or none, changes nothing; nor does any status but `.completed`.
    #expect(SearchResultsView.flashStatus(.completed, turn: handled, sessionId: "s2") == .completed)
    #expect(SearchResultsView.flashStatus(.completed, turn: nil, sessionId: "s1") == .completed)
    #expect(SearchResultsView.flashStatus(.streaming, turn: handled, sessionId: "s1") == .streaming)
  }

  @Test func onlyAPageWithATripCardOrAHeldPageStaysOnTheAnswer() {  // Task 13 review, Minor 1
    let page = TripTurnSurface.results(sessionId: "s1")
    // A follow-up answered as a search ("plan me 3 days"): its new itinerary opens on its Day.
    var searched = TripTurn(requestId: "r2", text: "plan me 3 days", surface: page)
    searched.fold(TripEvents.progress("searching", id: "e1"))
    searched.fold(Events.complete("s1", id: "e2"))
    #expect(!SearchResultsView.keepsAnswer(turn: searched, holdsPage: false, sessionId: "s1"))
    // A page showing a card stays on the answer, with the card.
    #expect(SearchResultsView.keepsAnswer(turn: Self.appliedTurn(page), holdsPage: false, sessionId: "s1"))
    // A held page, while its turn runs before any card, stays too.
    let running = TripTurn(requestId: "r3", text: "add a cafe", surface: page)
    #expect(SearchResultsView.keepsAnswer(turn: running, holdsPage: true, sessionId: "s1"))
    #expect(!SearchResultsView.keepsAnswer(turn: running, holdsPage: true, sessionId: "s2"))  // another page is held
    // Another page's card, or no turn, leaves the Day rule as it was.
    #expect(!SearchResultsView.keepsAnswer(turn: Self.appliedTurn(.results(sessionId: "s2")), holdsPage: false, sessionId: "s1"))
    #expect(!SearchResultsView.keepsAnswer(turn: nil, holdsPage: false, sessionId: "s1"))
  }

  @Test func aResultsPageScrollsToItsTurnWhenItFirstShows() {  // final review I1
    let page = TripTurnSurface.results(sessionId: "s1")
    // Nothing of this page's turn shows: nothing to scroll to.
    #expect(SearchResultsView.turnScroll(nil, holdsPage: false, sessionId: "s1") == nil)
    let running = TripTurn(requestId: "r1", text: "add a cafe", surface: page)
    #expect(SearchResultsView.turnScroll(running, holdsPage: false, sessionId: "s1") == nil)
    // The in-flight bubble, then the answer: each a new key, so each scrolls once.
    let inFlight = SearchResultsView.turnScroll(running, holdsPage: true, sessionId: "s1")
    #expect(inFlight == .init(requestId: "r1", isAnswer: false, notice: nil))
    let answered = SearchResultsView.turnScroll(Self.appliedTurn(page), holdsPage: false, sessionId: "s1")
    #expect(answered == .init(requestId: "r1", isAnswer: true, notice: nil))
    // A pick, a notice (Try again, the edit limit), or "That's already been handled." is an answer too.
    var picked = running
    var candidate = Loci_Chat_TripCandidate()
    candidate.tripID = "t1"
    picked.fold(TripEvents.tripPick([candidate], id: "e1"))
    #expect(SearchResultsView.turnScroll(picked, holdsPage: true, sessionId: "s1")?.isAnswer == true)
    var dropped = running
    dropped.notice = .dropped(TripEditCopy.dropped)
    let droppedKey = SearchResultsView.turnScroll(dropped, holdsPage: false, sessionId: "s1")
    #expect(droppedKey == .init(requestId: "r1", isAnswer: true, notice: dropped.notice))
    var handled = running
    handled.fold(Events.complete("", id: "e1"))
    #expect(SearchResultsView.turnScroll(handled, holdsPage: false, sessionId: "s1")?.isAnswer == true)
    // A notice under a card that already showed is new: it scrolls again.
    var limited = Self.appliedTurn(page)
    limited.notice = .editLimit("limit text")
    #expect(SearchResultsView.turnScroll(limited, holdsPage: false, sessionId: "s1") != answered)
    // The same answer redrawn (a replay) keeps its key: no second scroll.
    var replayed = Self.appliedTurn(page)
    replayed.fold(TripEvents.tripEdit(TripEvents.payload(prior: 3, applied: 4), id: "e9"))
    #expect(SearchResultsView.turnScroll(replayed, holdsPage: false, sessionId: "s1") == answered)
    // Another page's turn, and a follow-up answered as a search, scroll nothing here.
    #expect(SearchResultsView.turnScroll(Self.appliedTurn(.results(sessionId: "s2")), holdsPage: true, sessionId: "s1") == nil)
    var searched = running
    searched.fold(TripEvents.progress("searching", id: "e1"))
    #expect(SearchResultsView.turnScroll(searched, holdsPage: false, sessionId: "s1") == nil)
  }

  @Test func theSurfaceIsReportedByItsKindOnly() {
    #expect(TripTurnCards.analyticsSurface(.discover) == "discover")
    #expect(TripTurnCards.analyticsSurface(.assistant) == "assistant")
    #expect(TripTurnCards.analyticsSurface(.results(sessionId: "s1")) == "results")
    #expect(TripTurnCards.analyticsSurface(.planner(tripId: "t1")) == "planner")
  }
}
