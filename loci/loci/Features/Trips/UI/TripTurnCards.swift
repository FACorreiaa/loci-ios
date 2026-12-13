import LociConnectProto
import SwiftUI

/// A trip turn's answer, drawn where the traveller typed it: the composer panels,
/// a results page's transcript and the planner sheet. One surface each, so an
/// edit typed on Discover never shows in the Ask Loci tab's panel.
struct TripTurnCards: View {
  let surface: TripTurnSurface
  let showsProposals: Bool
  /// The words the page's own user bubble shows; nil off a results page.
  let pageQuery: String?
  let onOpenTrip: ((String) -> Void)?
  /// Told when a tap here sent a request (Search instead, Try again, a pick), so a composer
  /// waits for its start: a request the server answers as a search pushes its page, as a send does.
  let onSearchStarted: () -> Void

  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  private var controller: SearchSessionController { .shared }

  init(
    surface: TripTurnSurface,
    showsProposals: Bool = true,
    pageQuery: String? = nil,
    onOpenTrip: ((String) -> Void)? = nil,
    onSearchStarted: @escaping () -> Void = {}
  ) {
    self.surface = surface
    self.showsProposals = showsProposals
    self.pageQuery = pageQuery
    self.onOpenTrip = onOpenTrip
    self.onSearchStarted = onSearchStarted
  }

  /// The turn when it is this surface's and has something to show.
  nonisolated static func turn(_ turn: TripTurn?, for surface: TripTurnSurface) -> TripTurn? {
    guard let turn, turn.surface == surface, turn.isVisible else { return nil }
    return turn
  }

  /// A results page's own turn while it runs before its first card: the page shows the typed
  /// words and a working state, since `isVisible` is still false.
  nonisolated static func inFlight(_ turn: TripTurn?, for surface: TripTurnSurface, holdsPage: Bool) -> TripTurn? {
    guard holdsPage, let turn, case .results = surface, turn.surface == surface, !turn.isVisible else { return nil }
    return turn
  }

  /// The surface as analytics names it: its kind, never the session or the trip.
  nonisolated static func analyticsSurface(_ surface: TripTurnSurface) -> String {
    switch surface {
    case .discover: "discover"
    case .assistant: "assistant"
    case .results: "results"
    case .planner: "planner"
    }
  }

  /// The traveller's words to show as a user bubble above the cards; nil when the page already shows them.
  /// Only a results page: after a handled follow-up its transcript is back on the original query.
  nonisolated static func typedText(_ turn: TripTurn, pageQuery: String?) -> String? {
    guard case .results = turn.surface, let pageQuery else { return nil }
    let typed = turn.text.trimmingCharacters(in: .whitespacesAndNewlines)
    return pageQuery.trimmingCharacters(in: .whitespacesAndNewlines) == typed ? nil : turn.text
  }

  /// The turn's proposals in server order, less the hotel report's own: the report card draws that one.
  nonisolated static func proposals(_ turn: TripTurn, stayProposalID: String?) -> [Loci_Chat_ActionProposal] {
    turn.proposals.filter { $0.id != stayProposalID }
  }

  /// A tap sent a request: nothing ran before it, and one runs now. A no-op tap sends nothing.
  nonisolated static func sent(wasActive: Bool, isActive: Bool) -> Bool { !wasActive && isActive }

  /// A card goes once it is turned down or applied, as on the planner sheet; a replaced plan stays as "Plan replaced.".
  nonisolated static func showsProposal(_ proposal: Loci_Chat_ActionProposal, state: TripActionsModel.CardState) -> Bool {
    switch state {
    case .dismissed: false
    case .applied: if case .replacePlan = proposal.action.kind { true } else { false }
    case .ready, .applying, .failed, .limited: true
    }
  }

  var body: some View {
    if let turn = Self.turn(controller.tripTurn, for: surface) {
      VStack(alignment: .leading, spacing: 12) { rows(turn) }
        .accessibilityElement(children: .contain)
        .animation(reduceMotion ? nil : .snappy, value: turn)
    } else if let turn = Self.inFlight(controller.tripTurn, for: surface, holdsPage: controller.holdsPage) {
      VStack(alignment: .leading, spacing: 12) {
        if let text = Self.typedText(turn, pageQuery: pageQuery) {
          MuseBubble(role: .user) { Text(verbatim: text) }
        }
        // The header says "is thinking"; this only marks where the answer will land.
        MuseBubble(role: .agent) { ProgressView().controlSize(.small) }.accessibilityHidden(true)
      }
    }
  }

  /// The typed words, the edit, the pick, the notice, the proposals, then "That's already been handled.".
  @ViewBuilder private func rows(_ turn: TripTurn) -> some View {
    if let text = Self.typedText(turn, pageQuery: pageQuery) {
      MuseBubble(role: .user) { Text(verbatim: text) }
    }
    if let edit = turn.edit {
      TripEditCardView(edit: edit, searchedInstead: turn.searchedInstead, onSearchInstead: { searchInstead() }, onOpenTrip: openTrip)
    }
    if !turn.pick.isEmpty { pickCard(turn) }
    if let notice = turn.notice {
      TripNoticeView(notice: notice, onRetry: retry, onSearchInstead: searchOffer(turn))
    }
    if showsProposals {
      let suggests = turn.edit?.awaitsOwner == true
      ForEach(shownProposals(turn), id: \.id) { proposal in proposalCard(proposal, isSuggestion: suggests) }
    }
    if turn.showsHandledCopy {
      MuseBubble(role: .agent) { Text(verbatim: TripEditCopy.handled) }
    }
  }

  private func pickCard(_ turn: TripTurn) -> some View {
    TripPickCardView(
      title: turn.pickTitle,
      candidates: turn.pick,
      pickedTripID: turn.pickedTripID,
      isBusy: controller.state.isActive,
      onPick: pick
    )
  }

  private func shownProposals(_ turn: TripTurn) -> [Loci_Chat_ActionProposal] {
    Self.proposals(turn, stayProposalID: controller.state.stayProposal?.id).filter {
      Self.showsProposal($0, state: TripActionsModel.forTrip($0.tripID).state($0.id))
    }
  }

  /// Applied against the trip's version read the moment before, as the chat's hotel report does.
  private func proposalCard(_ proposal: Loci_Chat_ActionProposal, isSuggestion: Bool) -> some View {
    let actions = TripActionsModel.forTrip(proposal.tripID)
    return TripActionCardView(
      proposal: proposal,
      state: actions.state(proposal.id),
      // The version is read when the card is confirmed.
      canApply: true,
      isSuggestion: isSuggestion,
      onApply: { option in
        Task {
          let applied = await actions.applyReadingVersion(proposal, option: option) {
            try? await TripAPI.trip(id: proposal.tripID).version
          }
          if applied { AskLociController.shared.tripChanged() }
        }
      },
      onDismiss: { Task { await actions.dismiss(proposal) } }
    )
  }

  /// Search instead once: after it the notice offers only Try again.
  private func searchOffer(_ turn: TripTurn) -> (() -> Void)? {
    guard !turn.searchedInstead else { return nil }
    return { searchInstead() }
  }

  private func pick(_ tripID: String) {
    let sent = continuing { controller.pick(tripID: tripID) }
    if sent { Analytics.capture(.tripPickChosen, ["surface": Self.analyticsSurface(surface)]) }
  }

  private func retry() { continuing { controller.retry() } }

  /// True when the tap sent a request.
  @discardableResult private func continuing(_ send: () -> Void) -> Bool {
    let wasActive = controller.state.isActive
    send()
    guard Self.sent(wasActive: wasActive, isActive: controller.state.isActive) else { return false }
    onSearchStarted()
    return true
  }

  /// A tap that sent nothing (already searched, or a request running) leaves the composer as it was.
  private func searchInstead() {
    guard controller.searchInstead() else { return }
    Analytics.capture(.tripEditSearchInstead, ["surface": Self.analyticsSurface(surface)])
    onSearchStarted()
  }

  private func openTrip(_ id: String) {
    if let onOpenTrip {
      onOpenTrip(id)
    } else {
      AppRouter.shared.open(.trip(id: id))
    }
  }
}
