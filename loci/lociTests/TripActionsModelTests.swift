import LociConnectProto
import Testing

@testable import loci

actor StubTripActions: TripActionService {
  var applyResult: Result<Loci_Chat_ApplyTripActionResponse, TripActionError> = .success(.init())

  struct Applied: Equatable {
    let proposalID: String
    let option: Int?
    let baseVersion: Int64
  }

  private(set) var applied: [Applied] = []
  private(set) var dismissed: [String] = []

  func setApply(_ result: Result<Loci_Chat_ApplyTripActionResponse, TripActionError>) { applyResult = result }

  func apply(proposalID: String, option: Int?, baseVersion: Int64) async throws(TripActionError) -> Loci_Chat_ApplyTripActionResponse {
    applied.append(Applied(proposalID: proposalID, option: option, baseVersion: baseVersion))
    return try applyResult.get()
  }

  func dismiss(proposalID: String) async throws(TripActionError) {
    dismissed.append(proposalID)
  }
}

@MainActor
struct TripActionsModelTests {
  private func proposal(_ id: String) -> Loci_Chat_ActionProposal {
    var p = Loci_Chat_ActionProposal()
    p.id = id
    p.tripID = "t1"
    return p
  }

  @Test func applySendsTheVersionAndReturnsTheTrip() async {
    let stub = StubTripActions()
    var response = Loci_Chat_ApplyTripActionResponse()
    response.trip.version = 4
    await stub.setApply(.success(response))
    let model = TripActionsModel(service: stub)
    let trip = await model.apply(proposal("p1"), option: 1, baseVersion: 3)
    #expect(trip?.version == 4)
    #expect(model.state("p1") == .applied)
    let calls = await stub.applied
    #expect(calls == [StubTripActions.Applied(proposalID: "p1", option: 1, baseVersion: 3)])
  }

  @Test func aStaleTripKeepsTheCardAndSaysSo() async {
    let stub = StubTripActions()
    await stub.setApply(.failure(TripActionError(kind: .stale, message: "x")))
    let model = TripActionsModel(service: stub)
    let trip = await model.apply(proposal("p1"), option: nil, baseVersion: 3)
    #expect(trip == nil)
    if case .failed(let text) = model.state("p1") { #expect(text.contains("changed")) } else { Issue.record("expected failed") }
    #expect(model.needsReload)
  }

  @Test func aRePlanLimitKeepsTheCard() async {
    let stub = StubTripActions()
    await stub.setApply(.failure(TripActionError(kind: .limit, message: "You've used today's AI re-plans. Try again tomorrow.")))
    let model = TripActionsModel(service: stub)
    model.collect([proposal("p1")], forTrip: "t1")
    let trip = await model.apply(proposal("p1"), option: nil, baseVersion: 3)
    #expect(trip == nil)
    #expect(model.state("p1") == .limited("You've used today's AI re-plans. Try again tomorrow."))
    #expect(model.cards.map(\.id) == ["p1"])
    #expect(!model.needsReload)
  }

  @Test func aLimitedHotelProposalReadsAsFailedOnTheReport() {
    let state = HotelReportCard.addState(picked: nil, proposal: .limited("No more today."), tapped: 0, names: ["A"], confirmation: nil)
    #expect(state == .failed("No more today."))
  }

  @Test func noVersionYetAppliesNothing() async {
    let stub = StubTripActions()
    let model = TripActionsModel(service: stub)
    #expect(await model.apply(proposal("p1"), option: nil, baseVersion: nil) == nil)
    #expect(await stub.applied.isEmpty)
  }

  @Test func dismissTellsTheServerAndHidesTheCard() async {
    let stub = StubTripActions()
    let model = TripActionsModel(service: stub)
    await model.dismiss(proposal("p2"))
    #expect(await stub.dismissed == ["p2"])
    #expect(model.state("p2") == .dismissed)
  }
}

@MainActor
struct TripActionsBookTests {
  private func proposal(_ id: String, trip: String = "t1") -> Loci_Chat_ActionProposal {
    var p = Loci_Chat_ActionProposal()
    p.id = id
    p.tripID = trip
    return p
  }

  @Test func cardsSurviveTheNextTurnAndAreKeptOnce() {
    let model = TripActionsModel(service: StubTripActions())
    model.collect([proposal("p1"), proposal("p2")], forTrip: "t1")
    model.collect([proposal("p3"), proposal("p1")], forTrip: "t1")  // turn 2: the stream state was reset
    model.collect([proposal("x", trip: "t2")], forTrip: "t1")  // another trip's card is not this sheet's
    #expect(model.cards.map(\.id) == ["p1", "p2", "p3"])
  }

  @Test func appliedAndDismissedCardsLeaveTheList() async {
    let model = TripActionsModel(service: StubTripActions())
    model.collect([proposal("p1"), proposal("p2")], forTrip: "t1")
    await model.dismiss(proposal("p1"))
    #expect(model.cards.map(\.id) == ["p2"])
  }

  @Test func eachTripKeepsOneModelForTheSession() {
    let first = TripActionsModel.forTrip("trip-a")
    let again = TripActionsModel.forTrip("trip-a")
    #expect(first === again)
    #expect(TripActionsModel.forTrip("trip-a") !== TripActionsModel.forTrip("trip-b"))
  }

  @Test func askingReplacesOnlyAnotherRunningSearch() {
    #expect(TripPlannerSheet.replacesAnotherSearch(isActive: true, runningTripId: nil, tripId: "t1"))
    #expect(TripPlannerSheet.replacesAnotherSearch(isActive: true, runningTripId: "t2", tripId: "t1"))
    #expect(!TripPlannerSheet.replacesAnotherSearch(isActive: true, runningTripId: "t1", tripId: "t1"))
    #expect(!TripPlannerSheet.replacesAnotherSearch(isActive: false, runningTripId: nil, tripId: "t1"))
  }
}
