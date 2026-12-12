import LociConnectProto
import SwiftUI

/// "Ask the planner": a chat about this trip. A turn can change the trip
/// without a tap (an AI edit, shown as the edited-trip card with Undo, and
/// handed to the trip page at once) or propose changes as cards that wait for
/// one. A turn that is a normal answer instead offers to open it.
struct TripPlannerSheet: View {
  let trip: Loci_Trip_TripDraft
  /// The trip's version now, for the card's base_version; nil while loading.
  let currentVersion: () -> Int64?
  let onTripChanged: (Loci_Trip_TripDraft) -> Void
  let onReloadTrip: () async -> Void

  @Environment(\.dismiss) private var dismiss
  @State private var message = ""
  @State private var actions: TripActionsModel
  @State private var startError: String?
  @State private var confirmReplace = false
  private var controller: SearchSessionController { .shared }

  init(
    trip: Loci_Trip_TripDraft,
    currentVersion: @escaping () -> Int64?,
    onTripChanged: @escaping (Loci_Trip_TripDraft) -> Void,
    onReloadTrip: @escaping () async -> Void
  ) {
    self.trip = trip
    self.currentVersion = currentVersion
    self.onTripChanged = onTripChanged
    self.onReloadTrip = onReloadTrip
    _actions = State(initialValue: .forTrip(trip.id))
  }

  /// Asking starts a search, and the controller runs one at a time. Replacing
  /// one about something else (a Discover search, another trip) is the
  /// traveller's call, as it is in the search composer.
  static func replacesAnotherSearch(isActive: Bool, runningTripId: String?, tripId: String) -> Bool {
    isActive && runningTripId != tripId
  }

  /// The controller is shared with every other search: what it holds is this
  /// sheet's only while its search is about this trip.
  private var isOurs: Bool { Self.isOurs(surface: controller.currentSurface, runningTripId: controller.currentTripId, tripId: trip.id) }

  /// A request typed somewhere is that surface's: here only when it was typed in this sheet, whose
  /// Search instead clears the trip id. A pick of this trip made on Discover is not the planner's.
  /// A request with no surface keeps the old rule: the running trip is this one.
  nonisolated static func isOurs(surface: TripTurnSurface?, runningTripId: String?, tripId: String) -> Bool {
    guard let surface else { return runningTripId == tripId }
    return surface == .planner(tripId: tripId)
  }

  /// Open trip from a card in this sheet: closing it is enough for its own trip, which sits under
  /// the sheet; the router would push that trip again. Only another trip is opened.
  nonisolated static func opensAnotherTrip(_ id: String, from tripId: String) -> Bool { id != tripId }

  /// The trip an applied AI edit of this trip left, for the page under the sheet. A replay carries the
  /// trip as it is now, so after an Undo it hands back the restored trip, which is harmless.
  nonisolated static func adopts(_ edit: TripEditModel?, tripId: String) -> Loci_Trip_TripDraft? {
    guard let edit, edit.state == .applied, edit.tripID == tripId else { return nil }
    return edit.trip
  }

  private var failure: String? {
    guard isOurs, case .failed(let text) = controller.state.status, text != SearchState.stoppedMessage else { return nil }
    return text
  }

  /// The server sets `owner` only when someone else's trip is read: then the
  /// asks are a co-planner's suggestions for that owner.
  private var intro: String {
    trip.hasOwner
      ? "Ask for places to add, swap or move on \(trip.title): they go to \(trip.owner.shownName) as suggestions."
      : "Ask for dates, hotels, places to add or swap, or flights for \(trip.title)."
  }

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 12) {
          Text(intro).font(.lociCaption(13)).foregroundStyle(Color.lociMutedInk)
          // Its proposals are this sheet's own cards below, collected across turns.
          TripTurnCards(
            surface: .planner(tripId: trip.id),
            showsProposals: false,
            onOpenTrip: { id in
              dismiss()
              if Self.opensAnotherTrip(id, from: trip.id) { AppRouter.shared.open(.trip(id: id)) }
            }
          )
          if let report { hotelReport(report) }
          ForEach(cards, id: \.id) { proposal in
            TripActionCardView(
              proposal: proposal,
              state: actions.state(proposal.id),
              canApply: currentVersion() != nil,
              isSuggestion: trip.hasOwner,
              onApply: { option in Task { await apply(proposal, option) } },
              onDismiss: { Task { await actions.dismiss(proposal) } }
            )
          }
          if let error = startError ?? failure {
            Text(error).font(.lociCaption(13)).foregroundStyle(Color.lociDestructive)
          }
          if isOurs, controller.state.isActive { ProgressView() }
          if isOurs, let link = controller.startedLink {
            Button("See the answer") { dismiss(); AppRouter.shared.open(link) }
              .buttonStyle(MusePillButtonStyle())
          }
        }
        .padding(LociTheme.defaultPadding)
      }
      .safeAreaInset(edge: .bottom) { composer }
      .navigationTitle("Planner")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } } }
      .onAppear(perform: collect)
      .onChange(of: controller.state.proposals) { _, _ in collect() }
      .onChange(of: controller.tripTurn?.edit) { _, edit in
        if let next = Self.adopts(edit, tripId: trip.id) { onTripChanged(next) }
      }
      .confirmationDialog("A search is still running. Replace it?", isPresented: $confirmReplace, titleVisibility: .visible) {
        Button("Ask the planner instead", role: .destructive) { Task { await send() } }
      }
    }
    // The Undo toast: the tab bar's is hidden behind the sheet.
    .actionToastHost()
  }

  /// A hotel comparison this trip's planner turn brought back.
  private var report: Loci_Chat_HotelComparisonReport? { isOurs ? controller.state.hotelReport : nil }

  /// The report's own proposal, when it is for this trip: its options are the
  /// report's Add buttons, so it is not drawn again as a card.
  private var stayProposal: Loci_Chat_ActionProposal? {
    guard isOurs, let proposal = controller.state.stayProposal, proposal.tripID == trip.id else { return nil }
    return proposal
  }

  private var cards: [Loci_Chat_ActionProposal] {
    guard let folded = stayProposal else { return actions.cards }
    return actions.cards.filter { $0.id != folded.id }
  }

  private func hotelReport(_ report: Loci_Chat_HotelComparisonReport) -> some View {
    HotelReportCard(
      report: report,
      surface: .planner,
      proposal: stayProposal.map { proposal in
        HotelReportCard.Proposal(tripID: proposal.tripID, state: actions.state(proposal.id)) { option in
          Task { await apply(proposal, option) }
        }
      },
      sentToOwner: trip.hasOwner && stayProposal != nil,
      onOpenTrip: { id in
        dismiss()
        // This sheet sits on the trip it was added to, unless another was picked.
        if id != trip.id { AppRouter.shared.open(.trip(id: id)) }
      },
      onPlan: { prompt in
        dismiss()
        AppRouter.shared.open(.plan(prompt: prompt))
      }
    )
  }

  private var composer: some View {
    HStack {
      TextField("12 to 15 Nov, 4-star hotels…", text: $message, axis: .vertical)
        .textFieldStyle(.roundedBorder)
      Button("Send") {
        if Self.replacesAnotherSearch(isActive: controller.state.isActive, runningTripId: controller.currentTripId, tripId: trip.id) {
          confirmReplace = true
        } else {
          Task { await send() }
        }
      }
      .disabled(message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || (isOurs && controller.state.isActive))
    }
    .padding(LociTheme.defaultPadding)
    .background(Color.lociPaper)
  }

  /// Cards that arrived, including while the sheet was closed.
  private func collect() {
    guard isOurs else { return }
    actions.collect(controller.state.proposals, forTrip: trip.id)
    // A handled turn puts the search state back; its cards stay on the turn.
    if let turn = TripTurnCards.turn(controller.tripTurn, for: .planner(tripId: trip.id)) {
      actions.collect(turn.proposals, forTrip: trip.id)
    }
  }

  private func send() async {
    let text = message
    message = ""
    startError = nil
    do {
      try await controller.start(query: text, cityName: trip.cityName, tripId: trip.id, surface: .planner(tripId: trip.id))
    } catch {
      startError = error.localizedDescription
    }
  }

  private func apply(_ proposal: Loci_Chat_ActionProposal, _ option: Int?) async {
    if let next = await actions.apply(proposal, option: option, baseVersion: currentVersion()) {
      onTripChanged(next)
    } else if actions.needsReload {
      await onReloadTrip()
      actions.reloaded()
    }
  }
}
