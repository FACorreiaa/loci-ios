import SwiftUI

/// "Best order": asks the server for a shorter order of the day, then shows
/// what it would save before anything changes. Taking it is one reorder.
struct LiveBestOrder: View {
  let store: LiveDayStore

  var body: some View {
    if let suggestion = store.suggestion {
      LiveOrderSuggestionCard(suggestion: suggestion, stops: store.stops) {
        store.acceptSuggestion()
        LiveDayAnalytics.edited("best_order", method: "suggested")
      } keep: {
        store.dismissSuggestion()
      }
      .liveRow()
    } else if store.canSuggestOrder || store.isSuggesting {
      Button {
        Task { await store.suggestOrder() }
      } label: {
        HStack(spacing: 8) {
          Label("Best order", systemImage: "arrow.triangle.swap").font(.lociHeadline(15)).foregroundStyle(Color.lociInk)
          Spacer(minLength: 0)
          if store.isSuggesting { ProgressView().controlSize(.small) }
        }
        .frame(maxWidth: .infinity, minHeight: LociTheme.minTapTarget, alignment: .leading)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .disabled(store.isSuggesting)
      .accessibilityHint("Finds a shorter order for the stops still to see. Nothing changes until you choose it.")
      .accessibilityIdentifier("live-best-order")
      .liveRow()
    }
  }
}

/// The suggested order, its saving, and the choice.
struct LiveOrderSuggestionCard: View {
  let suggestion: OrderSuggestion
  /// The day's stops as they are now, for their names.
  let stops: [LiveStop]
  let use: () -> Void
  let keep: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(verbatim: Self.headline(suggestion))
        .font(.lociHeadline(16)).foregroundStyle(Color.lociInk)
        .accessibilityAddTraits(.isHeader)
      Text(verbatim: Self.route(suggestion, stops: stops))
        .font(.lociCaption(13)).foregroundStyle(Color.lociInk)
        .fixedSize(horizontal: false, vertical: true)
      Text("Measured in straight lines. Locked and timed stops keep their place.")
        .font(.lociCaption(12)).foregroundStyle(Color.lociMutedInk)
        .fixedSize(horizontal: false, vertical: true)
      AdaptiveStack(spacing: 8) {
        Button("Use this order", action: use)
          .buttonStyle(.borderedProminent).tint(Color.lociPrimary)
          .accessibilityIdentifier("live-best-order-use")
        Button("Keep mine", action: keep)
          .buttonStyle(.bordered).tint(Color.lociInk)
          .accessibilityIdentifier("live-best-order-keep")
      }
      .font(.lociCaption(13).weight(.semibold))
    }
    .padding(12)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Color.lociMuted, in: RoundedRectangle(cornerRadius: LociTheme.cornerRadius, style: .continuous))
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("live-best-order-card")
  }

  /// "About 1.4 km shorter".
  nonisolated static func headline(_ suggestion: OrderSuggestion) -> String {
    String(localized: "About \(LiveDayFormat.distance(suggestion.savedMeters)) shorter")
  }

  /// The stops the route visits, in the suggested order: "Casa Milà →
  /// Sagrada Família → La Boqueria". Stops it passes by are left out.
  nonisolated static func route(_ suggestion: OrderSuggestion, stops: [LiveStop]) -> String {
    let open = Dictionary(stops.filter(\.isOnRoute).map { ($0.id, $0.name) }) { first, _ in first }
    return suggestion.order.compactMap { open[$0] }.joined(separator: " → ")
  }
}
