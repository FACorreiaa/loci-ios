import Foundation
import LociConnectProto
import SwiftProtobuf
import Testing

@testable import loci

struct TripTurnTests {
  private static func isTrip(_ event: Loci_Chat_StreamEvent) -> Bool {
    event.payload.map(TripTurn.isTripEvent) ?? false
  }

  @Test func anAppliedEditNamesItsStopsFromTheTrip() {
    let trip = TripEvents.trip(version: 4, stops: [("s1", "Cafe A Brasileira", 1), ("s2", "LX Factory", 2)])
    let payload = TripEvents.payload(prior: 3, applied: 4, summary: "Added 1 stop.", added: ["s1"], changed: ["s2", "gone"], trip: trip)
    let edit = TripEditModel(payload, message: "", key: "r1")
    #expect(edit.state == .applied && edit.canUndo)
    #expect(edit.tripTitle == "Lisbon" && edit.key == "r1" && edit.priorVersion == 3 && edit.appliedVersion == 4)
    #expect(edit.added == [.init(id: "s1", name: "Cafe A Brasileira", dayNumber: 1)])
    #expect(edit.changed.map(\.id) == ["s2"])
    #expect(TripEditCopy.stopLine(edit.changed[0]) == "LX Factory · Day 2")
    #expect(TripEditCopy.title(edit) == "Trip updated")
  }

  @Test func aStopInBothListsCountsAsAdded() {
    let trip = TripEvents.trip(version: 4, stops: [("s1", "Cafe", 1)])
    let edit = TripEditModel(TripEvents.payload(prior: 3, applied: 4, added: ["s1"], changed: ["s1"], trip: trip), message: "", key: "r1")
    #expect(edit.added.map(\.id) == ["s1"] && edit.changed.isEmpty)
  }

  @Test func aFailedEditIsJudgedByTheEmptySummary() {  // ruling 1
    let failed = TripEditModel(TripEvents.payload(prior: 0, applied: 0), message: "Some new wording from the server", key: "r1")
    #expect(failed.state == .failed && failed.summary == "Some new wording from the server" && !failed.canUndo)
    let unchangedPayload = TripEvents.payload(prior: 3, applied: 3, summary: "It's already on day 2.")
    let unchanged = TripEditModel(unchangedPayload, message: TripEditCopy.failedFallback, key: "r1")
    #expect(unchanged.state == .unchanged && unchanged.summary == "It's already on day 2.")
  }

  @Test func placesNotFoundWinOverNothingToChange() {
    let payload = TripEvents.payload(prior: 3, applied: 3, summary: "s", unresolved: [("Pasteis de Belem", "Lisbon", 2)])
    let edit = TripEditModel(payload, message: "", key: "r1")
    #expect(edit.state == .notFound && edit.unresolved.count == 1)
    #expect(TripEditCopy.unresolvedLine(edit.unresolved[0]) == "\"Pasteis de Belem\" in Lisbon, day 2")
    let bare = TripEditModel(TripEvents.payload(prior: 3, applied: 3, unresolved: [("X", "", 0)]), message: "", key: "r1")
    #expect(TripEditCopy.unresolvedLine(bare.unresolved[0]) == "\"X\"")
    #expect(TripEditCopy.title(edit) == "Couldn't find those places")
  }

  @Test func aCoPlannerCannotUndo() {
    let edit = TripEditModel(TripEvents.payload(prior: 3, applied: 4, summary: "s", awaitsOwner: true), message: "", key: "r1")
    #expect(edit.state == .applied && edit.awaitsOwner && edit.trip == nil && !edit.canUndo)
  }

  @Test func aReplayedEditReplacesTheCardAndKeepsItsKey() {
    var turn = TripTurn(requestId: "r1", text: "add a cafe", surface: .discover)
    turn.fold(TripEvents.tripEdit(TripEvents.payload(prior: 3, applied: 4, summary: "a"), id: "e1"))
    turn.begin(requestId: "r2")
    turn.fold(TripEvents.tripEdit(TripEvents.payload(prior: 3, applied: 4, summary: "b"), id: "e9"))
    #expect(turn.edit?.key == "r1" && turn.edit?.summary == "b")
    #expect(turn.requestId == "r2" && turn.received == 1)
  }

  @Test func aPickTakesItsTitleFromTheMessage() {
    var lisbon = Loci_Chat_TripCandidate()
    lisbon.tripID = "t1"
    lisbon.title = "Lisbon"
    lisbon.cityName = "Lisbon"
    lisbon.dayCount = 3
    lisbon.savedAt.seconds = 10
    var porto = Loci_Chat_TripCandidate()
    porto.tripID = "t2"
    porto.title = "Porto"
    porto.cityName = "Porto"
    porto.dayCount = 1
    var turn = TripTurn(requestId: "r1", text: "add a cafe", surface: .assistant)
    turn.fold(TripEvents.tripPick([lisbon, porto], message: "Pick one", id: "e1"))
    #expect(turn.pick.map(\.tripID) == ["t1", "t2"] && turn.pickTitle == "Pick one" && turn.hasCards)
    var fallback = TripTurn(requestId: "r1", text: "x", surface: .assistant)
    fallback.fold(TripEvents.tripPick([lisbon], message: "", id: "e1"))
    #expect(fallback.pickTitle == "Which trip do you mean?")
    #expect(TripEditCopy.candidateLine(lisbon) == "Lisbon · 3 days · Saved")
    #expect(TripEditCopy.candidateLine(porto) == "Porto · 1 day · Draft")
    turn.pickedTripID = "t2"
    #expect(turn.pickedTitle == "Porto")
    #expect(TripEditCopy.picked("Porto") == "You picked Porto.")
  }

  @Test func aProposalIsKeptOnce() {
    var turn = TripTurn(requestId: "r1", text: "set dates", surface: .discover)
    turn.fold(TripEvents.proposal("p1", tripID: "t1", eventID: "e1"))
    turn.fold(TripEvents.proposal("p1", tripID: "t1", eventID: "e2"))
    #expect(turn.proposals.count == 1 && turn.received == 2 && turn.onlyTripEvents)
  }

  @Test func progressEndsTheTripOnlyRun() {  // ruling 2
    var turn = TripTurn(requestId: "r1", text: "more food", surface: .results(sessionId: "s1"))
    turn.fold(TripEvents.progress("Planning", id: "e1"))
    #expect(!turn.onlyTripEvents)
    var edit = TripTurn(requestId: "r1", text: "add a cafe", surface: .results(sessionId: "s1"))
    edit.fold(TripEvents.tripEdit(TripEvents.payload(prior: 3, applied: 4), id: "e1"))
    edit.fold(Events.complete("", id: "e2"))
    #expect(edit.onlyTripEvents && edit.done)
    #expect(Self.isTrip(TripEvents.tripEdit(TripEvents.payload(prior: 0, applied: 0), id: "e")))
    #expect(!Self.isTrip(TripEvents.progress("p", id: "e")))
  }

  @Test func aTurnWithOnlyCompleteShowsTheHandledLine() {
    var turn = TripTurn(requestId: "r1", text: "x", surface: .discover)
    #expect(!turn.isVisible)
    turn.fold(Events.complete("", id: "e1"))
    #expect(turn.showsHandledCopy && turn.isVisible && !turn.hasCards)
    #expect(TripEditCopy.handled == "That's already been handled.")
    turn.notice = .dropped("x")
    #expect(!turn.showsHandledCopy && turn.isVisible)
  }

  @Test func beginKeepsTheCardsAndClearsTheRun() {
    var turn = TripTurn(requestId: "r1", text: "x", surface: .discover)
    turn.fold(TripEvents.proposal("p1", tripID: "t1", eventID: "e1"))
    turn.fold(Events.complete("", id: "e2"))
    turn.notice = .failed("x")
    turn.begin(requestId: "r2")
    #expect(turn.proposals.count == 1 && turn.notice == nil && !turn.done && turn.received == 0 && turn.onlyTripEvents)
  }

  @Test func theCopyIsTheDesigns() {
    #expect(TripEditCopy.handled == "That's already been handled.")
    #expect(TripEditCopy.failedFallback == "I couldn't work that change out. Nothing was changed.")
    #expect(TripEditCopy.pickFallback == "Which trip do you mean?")
    #expect(TripEditCopy.dropped == "The connection dropped before Lugarly answered. Try again.")
    #expect(TripEditCopy.planReplaced == "Plan replaced.")
    #expect(TripEditCopy.tripUpdated == "Trip updated")
    #expect(TripEditCopy.notFoundTitle == "Couldn't find those places")
    #expect(TripEditCopy.unchangedTitle == "Nothing to change")
    #expect(TripEditCopy.nothingChanged == "Nothing was changed.")
    #expect(TripEditCopy.added == "Added" && TripEditCopy.changed == "Changed")
    #expect(TripEditCopy.couldntFind == "Couldn't find")
    #expect(TripEditCopy.notAddedNote == "These weren't added. Check the spelling, or add them on the trip page.")
    #expect(TripEditCopy.coPlanner == "You're a co-planner on this trip, so your changes go to the owner as suggestions.")
    #expect(TripEditCopy.undoing == "Undoing…")
    #expect(TripEditCopy.undone == "Undone. Your trip is back to how it was.")
    #expect(
      TripEditCopy.undoStale
        == "This trip has changed since, so Undo can't put it back. Open History on the trip to restore an earlier version.")
    #expect(TripEditCopy.undoFailed == "Couldn't undo. Try again.")
    #expect(TripEditCopy.toastUndone == "Change undone")
    #expect(TripEditCopy.toastStale == "This trip has changed since. Use History on the trip to go back.")
    #expect(TripEditCopy.searchedInstead == "Searched instead")
    #expect(TripEditCopy.keepsChange == "Your trip keeps this change. Undo it if you didn't want it.")
    #expect(TripEditCopy.editLimitFallback == "You've used today's AI edits. You can still edit the trip by hand, or try again tomorrow.")
    #expect(TripEditCopy.replanLimitFallback == "You've used today's AI re-plans. Try again tomorrow.")
    #expect(TripEditCopy.aborted == "Still working on your last message. Try again in a moment.")
    #expect(TripEditCopy.replacePlanNote == "You can get your current plan back from History.")
    #expect(TripEditCopy.replacePlanConfirm == "Replace plan" && TripEditCopy.replacePlanDismiss == "Keep my plan")
    #expect(TripEditCopy.proposalSent == "Sent to the trip's planner. It's on the trip page for everyone to see.")
    var action = Loci_Chat_ReplacePlanAction()
    action.dayCount = 3
    action.stopCount = 12
    #expect(TripEditCopy.replacePlan(action, summary: "") == "Replace your plan with this: 3 days, 12 stops.")
    #expect(TripEditCopy.replacePlan(action, summary: "A new plan") == "A new plan")
    action.dayCount = 1
    action.stopCount = 1
    #expect(TripEditCopy.replacePlan(action, summary: "") == "Replace your plan with this: 1 day, 1 stop.")
  }
}
