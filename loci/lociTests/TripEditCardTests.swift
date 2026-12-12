import Connect
import LociConnectProto
import Testing

@testable import loci

struct TripEditCardTests {
  private static let lisbon = TripEvents.trip(
    version: 4,
    stops: [(id: "s1", name: "Cafe A Brasileira", day: 1), (id: "s2", name: "LX Factory", day: 2)]
  )

  private static func edit(_ payload: Loci_Chat_TripEditPayload, message: String = "") -> TripEditModel {
    TripEditModel(payload, message: message, key: "r1")
  }

  private let applied = edit(TripEvents.payload(prior: 3, applied: 4, summary: "Added 1 stop.", trip: lisbon))
  private let appliedInFull = edit(
    TripEvents.payload(
      prior: 3,
      applied: 4,
      summary: "Added 1 stop.",
      added: ["s1"],
      changed: ["s2"],
      unresolved: [(query: "X", city: "", day: 0)],
      trip: lisbon
    )
  )
  private let failed = edit(TripEvents.payload(prior: 3, applied: 3), message: "I couldn't tell which day.")
  private let silentFailure = edit(TripEvents.payload(prior: 3, applied: 3))
  private let notFound = edit(
    TripEvents.payload(prior: 3, applied: 3, summary: "s", unresolved: [(query: "Pasteis de Belem", city: "Lisbon", day: 2)])
  )
  private let unchanged = edit(TripEvents.payload(prior: 3, applied: 3, summary: "Day 2 already has a cafe."))
  private let coPlanner = edit(TripEvents.payload(prior: 3, applied: 4, summary: "Added 1 stop.", awaitsOwner: true, trip: lisbon))

  private func layout(
    _ edit: TripEditModel, undo: TripEditUndo.Status = .idle, searchedInstead: Bool = false, offersSearch: Bool = true
  ) -> TripEditCardLayout {
    TripEditCardLayout(edit, undo: undo, searchedInstead: searchedInstead, offersSearch: offersSearch)
  }

  @Test func eachStateHasItsTitleAndButtons() {
    #expect(TripEditCardLayout(applied, undo: .idle, searchedInstead: false, offersSearch: true).buttons == [.openTrip, .undo, .searchInstead])
    #expect(TripEditCardLayout(failed, undo: .idle, searchedInstead: false, offersSearch: true).buttons == [.searchInstead])
    #expect(TripEditCardLayout(notFound, undo: .idle, searchedInstead: false, offersSearch: true).buttons == [.searchInstead, .openTrip])
    #expect(TripEditCardLayout(unchanged, undo: .idle, searchedInstead: false, offersSearch: true).title == "Nothing to change")
    #expect(layout(unchanged).buttons == [.openTrip, .searchInstead])
    #expect(layout(applied).title == "Trip updated")
    #expect(layout(notFound).title == "Couldn't find those places")
  }

  @Test func aFailedCardHasNoTitleAndSaysWhatTheServerSaid() {
    let card = layout(failed)
    #expect(card.title == nil)
    #expect(card.lines == ["I couldn't tell which day."])
  }

  @Test func aFailedCardWithNoWordsFallsBackToTheDesignsCopy() {
    let card = layout(silentFailure)
    #expect(card.title == nil)
    #expect(card.lines == ["I couldn't work that change out. Nothing was changed."])
  }

  @Test func theLinesAreTheDesigns() {
    #expect(layout(notFound).lines == ["\"Pasteis de Belem\" in Lisbon, day 2", "Nothing was changed.", "s"])
    #expect(
      layout(appliedInFull).lines == [
        "Lisbon", "Added 1 stop.", "Added", "Cafe A Brasileira · Day 1", "Changed", "LX Factory · Day 2", "Couldn't find", "\"X\"",
        "These weren't added. Check the spelling, or add them on the trip page.",
      ])
    #expect(layout(applied).lines == ["Lisbon", "Added 1 stop."])
    #expect(layout(unchanged).lines == ["Day 2 already has a cafe."])
  }

  @Test func optionalLinesAreLeftOutWhenEmpty() {
    let quietNotFound = Self.edit(TripEvents.payload(prior: 3, applied: 3, unresolved: [(query: "X", city: "", day: 0)]))
    #expect(layout(quietNotFound).lines == ["\"X\"", "Nothing was changed."])
    // A co-planner's payload carries no trip, so there is no trip title line and no Undo.
    let suggestion = Self.edit(TripEvents.payload(prior: 3, applied: 4, summary: "Added 1 stop.", awaitsOwner: true))
    let card = layout(suggestion)
    #expect(card.lines == ["Added 1 stop.", "You're a co-planner on this trip, so your changes go to the owner as suggestions."])
    #expect(card.buttons == [.openTrip, .searchInstead])
  }

  @Test func theListLabelsAreHeadings() {
    let headings = layout(appliedInFull).rows.filter { $0.role == .heading }.map(\.text)
    #expect(headings == ["Added", "Changed", "Couldn't find"])
  }

  @Test func undoShowsItsProgressAndAFailureOffersItAgain() {
    let undoing = layout(applied, undo: .undoing)
    #expect(undoing.lines.last == "Undoing…")
    #expect(undoing.buttons == [.openTrip, .searchInstead])
    let again = layout(applied, undo: .failed)
    #expect(again.lines.last == "Couldn't undo. Try again.")
    #expect(again.buttons == [.openTrip, .undo, .searchInstead])
  }

  @Test func undoneLeavesOnlyOpenTrip() {
    let card = layout(applied, undo: .undone)
    #expect(card.lines.contains("Undone. Your trip is back to how it was."))
    #expect(card.buttons == [.openTrip])
  }

  @Test func aStaleTripPointsAtHistory() {
    let card = layout(applied, undo: .stale)
    #expect(card.lines.contains("This trip has changed since, so Undo can't put it back. Open History on the trip to restore an earlier version."))
    #expect(card.buttons == [.openTrip])
  }

  @Test func aCoPlannerIsToldAndCannotUndo() {
    let card = layout(coPlanner)
    #expect(card.lines.contains("You're a co-planner on this trip, so your changes go to the owner as suggestions."))
    #expect(card.buttons == [.openTrip, .searchInstead])
  }

  @Test func searchedInsteadKeepsUndoAndSaysSo() {
    let layout = TripEditCardLayout(applied, undo: .idle, searchedInstead: true, offersSearch: true)
    #expect(layout.buttons == [.openTrip, .undo])
    #expect(layout.lines.contains("Searched instead"))
    #expect(layout.lines.contains("Your trip keeps this change. Undo it if you didn't want it."))
    #expect(!TripEditCardLayout(applied, undo: .undone, searchedInstead: true, offersSearch: true).lines.contains { $0.hasPrefix("Your trip keeps") })
    #expect(!TripEditCardLayout(applied, undo: .stale, searchedInstead: true, offersSearch: true).lines.contains { $0.hasPrefix("Your trip keeps") })
    #expect(!TripEditCardLayout(coPlanner, undo: .idle, searchedInstead: true, offersSearch: true).lines.contains { $0.hasPrefix("Your trip keeps") })
    let failedSearch = TripEditCardLayout(failed, undo: .idle, searchedInstead: true, offersSearch: true)
    #expect(failedSearch.buttons.isEmpty)
    #expect(failedSearch.lines == ["I couldn't tell which day.", "Searched instead"])
  }

  @Test func askLociOffersNoSearch() {
    for edit in [applied, appliedInFull, failed, silentFailure, notFound, unchanged, coPlanner] {
      for status in [TripEditUndo.Status.idle, .undoing, .undone, .stale, .failed] {
        #expect(!layout(edit, undo: status, offersSearch: false).buttons.contains(.searchInstead))
      }
    }
    #expect(layout(applied, offersSearch: false).buttons == [.openTrip, .undo])
  }

  @Test func theEditLimitAlwaysOffersThePlans() {
    #expect(TripNoticeLayout(.editLimit("x"), offersSearch: true).buttons == [.searchInstead, .plans])
    #expect(TripNoticeLayout(.editLimit("x"), offersSearch: false).buttons == [.plans])
    #expect(TripNoticeLayout(.editLimit("x"), offersSearch: true).message == "x")
    #expect(TripNoticeLayout(.dropped(TripEditCopy.dropped), offersSearch: true).buttons == [.tryAgain])
    #expect(TripNoticeLayout(.inFlight(TripEditCopy.aborted), offersSearch: true).buttons == [.tryAgain])
    #expect(TripNoticeLayout(.failed("Couldn't reach the trip."), offersSearch: true).buttons == [.tryAgain])
    #expect(TripNoticeLayout(.failed("Couldn't reach the trip."), offersSearch: true).message == "Couldn't reach the trip.")
  }

  @Test func aPickedTripIsNamedAndTheRowsFollowTheController() {
    var lisbon = Loci_Chat_TripCandidate()
    lisbon.tripID = "t1"
    lisbon.title = "Lisbon long weekend"
    var porto = Loci_Chat_TripCandidate()
    porto.tripID = "t2"
    porto.title = "Porto"
    #expect(TripPickCardView.pickedLine([lisbon, porto], pickedTripID: "t2") == "You picked Porto.")
    #expect(TripPickCardView.pickedLine([lisbon, porto], pickedTripID: nil) == nil)
    #expect(TripPickCardView.pickedLine([lisbon, porto], pickedTripID: "gone") == nil)
    #expect(TripPickCardView.rowsDisabled(isBusy: false, pickedTripID: nil) == false)
    #expect(TripPickCardView.rowsDisabled(isBusy: true, pickedTripID: nil))
    #expect(TripPickCardView.rowsDisabled(isBusy: false, pickedTripID: "t1"))
  }

  @Test func aRefusedRePlanIsALimitByCodeAndHeader() {
    let header = ["X-Loci-Quota-Reason": ["replan_daily_limit"]]
    let silent = ConnectError(code: .resourceExhausted, message: nil, exception: nil, details: [], metadata: header)
    let limit = TripActionError(silent, fallback: "Couldn't make that change.")
    #expect(limit.kind == .limit)
    #expect(limit.message == "You've used today's AI re-plans. Try again tomorrow.")
    #expect(limit.userMessage == limit.message)
    let worded = ConnectError(code: .resourceExhausted, message: "Three re-plans a day on Free.", exception: nil, details: [], metadata: header)
    #expect(TripActionError(worded, fallback: "f").userMessage == "Three re-plans a day on Free.")
    let bare = ConnectError(code: .resourceExhausted, message: "m", exception: nil)
    #expect(TripActionError(bare, fallback: "f").kind == .other)
    let otherCode = ConnectError(code: .failedPrecondition, message: "trip version conflict", exception: nil, details: [], metadata: header)
    #expect(TripActionError(otherCode, fallback: "f").kind == .stale)
    let used = ConnectError(code: .failedPrecondition, message: "already applied", exception: nil)
    #expect(TripActionError(used, fallback: "f").kind == .gone)
  }

  @Test func replacePlanHasItsOwnButtons() {
    #expect(TripActionCardView.confirmTitle(.replacePlan(.init())) == "Replace plan")
    #expect(TripActionCardView.dismissTitle(.replacePlan(.init()), isSuggestion: false) == "Keep my plan")
    #expect(TripActionCardView.dismissTitle(.replacePlan(.init()), isSuggestion: true) == "Take back")
    #expect(TripActionCardView.confirmTitle(.searchFlights(.init())) == "Save to trip")
    #expect(TripActionCardView.confirmTitle(nil) == "Confirm")
    #expect(TripActionCardView.dismissTitle(nil, isSuggestion: false) == "Not now")
    #expect(TripActionCardView.dismissTitle(nil, isSuggestion: true) == "Take back")
    var action = Loci_Chat_ReplacePlanAction()
    action.dayCount = 3
    action.stopCount = 12
    #expect(TripEditCopy.replacePlan(action, summary: "") == "Replace your plan with this: 3 days, 12 stops.")
    #expect(TripEditCopy.planReplaced == "Plan replaced.")
  }

  @Test func anAppliedReplacePlanSaysSo() {
    var action = Loci_Chat_ReplacePlanAction()
    action.dayCount = 3
    action.stopCount = 12
    var proposal = Loci_Chat_ActionProposal()
    proposal.action.replacePlan = action
    #expect(TripActionCardView.bodyText(proposal, applied: false) == "Replace your plan with this: 3 days, 12 stops.")
    #expect(TripActionCardView.bodyText(proposal, applied: true) == "Plan replaced.")
    proposal.summary = "A slower plan with fewer museums."
    #expect(TripActionCardView.bodyText(proposal, applied: false) == "A slower plan with fewer museums.")
    var dates = Loci_Chat_ActionProposal()
    dates.summary = "Set dates"
    #expect(TripActionCardView.bodyText(dates, applied: true) == "Set dates")
  }

  @Test func theButtonCopyIsTheDesigns() {
    #expect(TripEditCopy.openTrip == "Open trip")
    #expect(TripEditCopy.searchInsteadAction == "Search instead")
    #expect(TripEditCopy.tryAgain == "Try again")
    #expect(TripEditCopy.seeProPlans == "See Pro plans")
    #expect(TripEditCopy.undo == "Undo")
  }
}
