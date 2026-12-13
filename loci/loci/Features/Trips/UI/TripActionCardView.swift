import LociConnectProto
import SwiftUI

/// One change the planner proposes (web: components/chat/TripActionCard.tsx).
struct TripActionCardView: View {
  let proposal: Loci_Chat_ActionProposal
  let state: TripActionsModel.CardState
  let canApply: Bool
  /// Someone else's trip: the card is the caller's suggestion, waiting for
  /// the owner, and can only be taken back.
  var isSuggestion = false
  let onApply: (_ option: Int?) -> Void
  let onDismiss: () -> Void

  /// A pick-one card: hotels from a search, or the hotels a comparison report looked at.
  private var isHotels: Bool {
    switch proposal.action.kind {
    case .searchHotels, .chooseStay: true
    default: false
    }
  }
  private var isFlight: Bool { if case .searchFlights = proposal.action.kind { true } else { false } }
  private var busy: Bool { state == .applying }
  private var isReplacePlan: Bool { if case .replacePlan = proposal.action.kind { true } else { false } }
  /// A confirmed re-plan stays as "Plan replaced." with nothing left to tap.
  private var isReplaced: Bool { isReplacePlan && state == .applied }

  /// "Replace plan" for a re-plan, "Save to trip" for a flight, else "Confirm".
  nonisolated static func confirmTitle(_ kind: Loci_Chat_TripAction.OneOf_Kind?) -> String {
    switch kind {
    case .replacePlan: TripEditCopy.replacePlanConfirm
    case .searchFlights: "Save to trip"
    default: "Confirm"
    }
  }

  /// A suggestion is taken back; a re-plan keeps the plan; anything else waits.
  nonisolated static func dismissTitle(_ kind: Loci_Chat_TripAction.OneOf_Kind?, isSuggestion: Bool) -> String {
    if isSuggestion { return "Take back" }
    if case .replacePlan = kind { return TripEditCopy.replacePlanDismiss }
    return "Not now"
  }

  /// The card's words: a re-plan's summary (else its counts), then "Plan replaced." once applied.
  nonisolated static func bodyText(_ proposal: Loci_Chat_ActionProposal, applied: Bool) -> String {
    guard case .replacePlan(let action) = proposal.action.kind else { return proposal.summary }
    return applied ? TripEditCopy.planReplaced : TripEditCopy.replacePlan(action, summary: proposal.summary)
  }

  private var confirmLabel: String {
    guard canApply else { return "Loading trip…" }
    return busy ? "Updating…" : Self.confirmTitle(proposal.action.kind)
  }

  var body: some View {
    MuseBubble(role: .agent) {
      VStack(alignment: .leading, spacing: 10) {
        Text(verbatim: Self.bodyText(proposal, applied: isReplaced)).font(.museBody)
        if isReplacePlan, !isReplaced {
          Text(verbatim: TripEditCopy.replacePlanNote).font(.lociCaption(13)).foregroundStyle(Color.museTextSecondary)
        }
        if isSuggestion {
          Text("Sent to the trip's planner. It's on the trip page for everyone to see.")
            .font(.lociCaption(13)).foregroundStyle(Color.museTextSecondary)
        }
        if isHotels, !isSuggestion {
          ForEach(proposal.options.enumerated(), id: \.offset) { index, option in
            Button { onApply(index) } label: {
              VStack(alignment: .leading) {
                Text(option.label)
                if !option.detail.isEmpty { Text(option.detail).font(.lociCaption(12)).foregroundStyle(Color.museTextSecondary) }
              }
            }
            .buttonStyle(MusePillButtonStyle())
            .disabled(busy || !canApply)
          }
        }
        if isFlight, case .flight(let flight)? = proposal.options.first?.choice {
          ForEach(flight.links.filter { $0.url.hasPrefix("https://") }, id: \.url) { link in
            if let url = URL(string: link.url) {
              Link(link.label, destination: url)
                .simultaneousGesture(TapGesture().onEnded { FlightAnalytics.clicked(.chat, link, FlightSearch(flight)) })
            }
          }
        }
        if case .failed(let text) = state {
          Text(text).font(.lociCaption(13)).foregroundStyle(Color.lociDestructive)
        }
        if case .limited(let text) = state {
          VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: text).font(.lociCaption(13)).foregroundStyle(Color.lociDestructive)
            Link(TripEditCopy.seeProPlans, destination: ProGate.pricingURL).font(.lociCaption(13).weight(.semibold))
          }
        }
        if !isReplaced { actions }
      }
    }
  }

  private var actions: some View {
    HStack {
      if !isSuggestion, !isHotels, !isFlight || !proposal.options.isEmpty {
        Button(confirmLabel) {
          onApply(isFlight ? 0 : nil)
        }
        .buttonStyle(MusePillButtonStyle())
        .disabled(busy || !canApply)
      }
      Button(Self.dismissTitle(proposal.action.kind, isSuggestion: isSuggestion), action: onDismiss)
        .buttonStyle(MusePillButtonStyle())
        .disabled(busy)
    }
  }
}
