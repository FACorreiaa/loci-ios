import SwiftUI

extension TravelMode {
  var title: String {
    switch self {
    case .walk: String(localized: "Walk")
    case .bike: String(localized: "Bike")
    case .car: String(localized: "Car")
    case .transit: String(localized: "Transit")
    }
  }

  var symbol: String {
    switch self {
    case .walk: "figure.walk"
    case .bike: "bicycle"
    case .car: "car.fill"
    case .transit: "tram.fill"
    }
  }
}

/// What a mode's tab says under its name.
nonisolated enum ModeTotal: Equatable, Sendable {
  /// Its legs are still coming.
  case loading
  /// No route, or nothing can say how long (transit with no answer).
  case unknown
  case time(String, spoken: String)

  /// The day's total in `mode`, as far as it is known.
  @MainActor static func of(_ mode: TravelMode, in store: LiveDayStore) -> ModeTotal {
    guard !store.plan.isEmpty else { return .unknown }
    guard let totals = store.totals(for: mode) else { return .loading }
    guard let text = LiveDayFormat.duration(totals.seconds, isEstimate: totals.isEstimate),
      let spoken = LiveDayFormat.spokenDuration(totals.seconds, isEstimate: totals.isEstimate)
    else { return .unknown }
    return .time(text, spoken: spoken)
  }
}

/// Walk, bike, car and transit, each with what the rest of the day costs
/// that way. Only the selected one is drawn on the map.
struct ModeTabs: View {
  let modes: [TravelMode]
  let selected: TravelMode
  let total: (TravelMode) -> ModeTotal
  let onSelect: (TravelMode) -> Void

  @Environment(\.dynamicTypeSize) private var typeSize

  var body: some View {
    // Large text: the chosen mode keeps its time, the others are their icon.
    // VoiceOver reads every time either way.
    let isLarge = typeSize.isAccessibilitySize
    HStack(spacing: 2) {
      ForEach(modes, id: \.self) { mode in
        ModeTab(mode: mode, total: total(mode), isSelected: mode == selected, showsText: !isLarge || mode == selected) { onSelect(mode) }
          .layoutPriority(isLarge && mode == selected ? 1 : 0)
      }
    }
    .padding(3)
    .background(Color.lociMuted, in: RoundedRectangle(cornerRadius: LociTheme.cornerRadius, style: .continuous))
    .accessibilityElement(children: .contain)
    .accessibilityLabel("How you're getting around")
  }
}

private struct ModeTab: View {
  let mode: TravelMode
  let total: ModeTotal
  let isSelected: Bool
  let showsText: Bool
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      HStack(spacing: 5) {
        Image(systemName: mode.symbol).font(.system(size: 14, weight: .semibold)).imageScale(.medium)
        if showsText {
          Text(verbatim: text).font(.lociCaption(13).weight(isSelected ? .semibold : .regular)).monospacedDigit().lineLimit(1)
            .minimumScaleFactor(0.6)
        }
      }
      .foregroundStyle(isSelected ? Color.lociInk : Color.lociMutedInk)
      .padding(.horizontal, 4)
      .frame(maxWidth: .infinity, minHeight: LociTheme.minTapTarget - 6)
      .background {
        if isSelected {
          RoundedRectangle(cornerRadius: LociTheme.cornerRadius - 3, style: .continuous).fill(Color.lociCard)
            .shadow(color: .black.opacity(0.08), radius: 1.5, y: 1)
        }
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(Text(verbatim: spoken))
    .accessibilityAddTraits(isSelected ? .isSelected : [])
    .accessibilityIdentifier("live-mode-\(mode.rawValue)")
  }

  private var text: String {
    switch total {
    case .loading: "…"
    case .unknown: mode.title
    case .time(let text, _): text
    }
  }

  private var spoken: String {
    switch total {
    case .loading: String(localized: "\(mode.title), working out the time")
    case .unknown: mode.title
    case .time(_, let spoken): "\(mode.title), \(spoken)"
    }
  }
}
