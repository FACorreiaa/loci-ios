import LociConnectProto
import SwiftUI

/// A shared trip's open suggestions (web: components/trip/TripProposals.tsx).
/// Everyone on the trip reacts; the owner applies or turns one down (a
/// co-planner applies too when the owner lets them); whoever suggested one
/// can take it back. The page owns the network: each action is
/// a closure that answers with the error to show, if any.
struct TripProposalsSection: View {
  let proposals: [Loci_Chat_ActionProposal]
  let isOwner: Bool
  /// Thumbs up and down are how a trip's members weigh in. On a trip nobody
  /// else is on there is nobody to weigh in with, and they are left out.
  var showsReactions = true
  /// The owner, or a co-planner the owner lets apply.
  let mayApply: Bool
  let currentUserID: String?
  /// The trip is loaded and confirmed by the server, so Apply has a version.
  let canApply: Bool
  let onApply: (Loci_Chat_ActionProposal) async -> Failure?
  let onDismiss: (Loci_Chat_ActionProposal) async -> String?
  let onReact: (Loci_Chat_ActionProposal, Int32) async -> Void

  @State private var busyID: String?
  @State private var errors: [String: Failure] = [:]

  var body: some View {
    Section("Suggestions · \(proposals.count)") {
      ForEach(proposals, id: \.id) { proposal in row(proposal) }
    }
  }

  private func row(_ p: Loci_Chat_ActionProposal) -> some View {
    let mine = currentUserID != nil && p.proposer.id == currentUserID
    let busy = busyID == p.id
    return VStack(alignment: .leading, spacing: 8) {
      HStack(alignment: .top, spacing: 10) {
        if p.source == .editor, p.hasProposer { UserAvatar(user: p.proposer, size: 28) }
        VStack(alignment: .leading, spacing: 2) {
          Text(Self.byline(p)).font(.lociCaption(12)).foregroundStyle(Color.lociMutedInk)
          Text(p.summary).font(.lociHeadline(15)).foregroundStyle(Color.lociInk)
        }
      }
      if let error = errors[p.id] {
        Text(error.message).font(.lociCaption(13)).foregroundStyle(Color.lociDestructive)
        if error.offersPlans {
          // Borderless, as the row's buttons: a tap elsewhere on the row opens nothing.
          Link(TripEditCopy.seeProPlans, destination: ProGate.pricingURL).font(.lociCaption(13).weight(.semibold))
            .buttonStyle(.borderless)
        }
      }
      HStack(spacing: 8) {
        if showsReactions {
          reaction(p, value: 1, count: p.upVotes, symbol: "hand.thumbsup", busy: busy)
          reaction(p, value: -1, count: p.downVotes, symbol: "hand.thumbsdown", busy: busy)
        }
        Spacer()
        if mayApply, !Self.needsPick(p) {
          Button(busy ? "Applying…" : "Apply") { run(p) { await onApply(p) } }
            .buttonStyle(.borderedProminent).tint(.lociCoralFill).controlSize(.small)
            .disabled(busy || !canApply)
        }
        if isOwner || mine {
          Button(Self.dismissLabel(p, isOwner: isOwner, mine: mine)) { run(p) { await onDismiss(p).map { Failure(message: $0) } } }
            .controlSize(.small).disabled(busy)
        }
      }
      .buttonStyle(.borderless)
    }
    .padding(.vertical, 4)
  }

  private func reaction(_ p: Loci_Chat_ActionProposal, value: Int32, count: Int32, symbol: String, busy: Bool) -> some View {
    let on = p.myReaction == value
    return Button {
      Task { await onReact(p, on ? 0 : value) }
    } label: {
      Label("\(count)", systemImage: on ? "\(symbol).fill" : symbol).font(.lociCaption(13)).monospacedDigit()
    }
    .buttonStyle(.bordered).tint(on ? .lociCoralFill : .secondary).controlSize(.small)
    .disabled(busy)
    .accessibilityLabel(value > 0 ? "Thumbs up, \(count)" : "Thumbs down, \(count)")
    .accessibilityAddTraits(on ? .isSelected : [])
  }

  private func run(_ p: Loci_Chat_ActionProposal, _ action: @escaping @MainActor () async -> Failure?) {
    busyID = p.id
    errors[p.id] = nil
    Task {
      errors[p.id] = await action()
      busyID = nil
    }
  }

  /// "Take back" is for a suggestion somebody made by hand. A card from the
  /// planner is nobody's to take back, the owner's own included: the owner
  /// turns it down.
  static func dismissLabel(_ p: Loci_Chat_ActionProposal, isOwner: Bool, mine: Bool) -> String {
    isOwner && (!mine || p.source != .editor) ? "Not now" : "Take back"
  }

  static func byline(_ p: Loci_Chat_ActionProposal) -> String {
    guard p.source == .editor else { return "From the trip planner" }
    return "\(p.hasProposer ? p.proposer.shownName : "Someone") suggests"
  }

  /// A hotel search, or a choice between compared hotels, needs a pick,
  /// which happens in the chat that proposed it.
  static func needsPick(_ p: Loci_Chat_ActionProposal) -> Bool {
    switch p.action.kind {
    case .searchHotels, .chooseStay: true
    default: false
    }
  }
}

extension TripProposalsSection {
  /// What a failed action shows under its suggestion. A re-plan limit adds
  /// "See Pro plans", Pro users included (owner rule: on every limit notice).
  nonisolated struct Failure: Equatable, Sendable {
    let message: String
    var offersPlans = false
  }
}

extension TripActionError {
  /// The kind decides the plans link, never the words.
  var tripPageFailure: TripProposalsSection.Failure { .init(message: tripPageMessage, offersPlans: kind == .limit) }

  /// What a failed apply means on the trip page, rather than in the chat.
  var tripPageMessage: String {
    switch kind {
    case .stale: "The trip just changed. It's reloaded: look again, then apply."
    case .gone: "This suggestion was already applied, turned down or has expired."
    case .invalid: "That stop or day is no longer on the trip. Turn this one down."
    case .limit, .other: userMessage
    }
  }
}
