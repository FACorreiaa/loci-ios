import SwiftUI

/// One of the search's other places, picked on the map: what it is, what it
/// would add to the walk, and what can be done with it. It sits at the top of
/// the sheet, so the map around the place stays in view.
struct LivePlaceCard: View {
  let place: DayPlace
  let insertion: CheapestInsert?
  /// Nil when the traveller cannot add stops here (read only, offline).
  var onAdd: (() -> Void)?
  /// Hotels only: the day's route starts there.
  var onStart: (() -> Void)?
  let onClose: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(alignment: .top, spacing: 8) {
        VStack(alignment: .leading, spacing: 2) {
          Text(verbatim: place.kind.label).lociCoordStyle(10, relativeTo: .caption)
          Text(verbatim: place.name).font(.lociHeadline(16)).foregroundStyle(Color.lociInk)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
        }
        Spacer(minLength: 0)
        Button(action: onClose) {
          Image(systemName: "xmark").font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.lociMutedInk)
            .frame(width: LociTheme.minTapTarget, height: LociTheme.minTapTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: String(localized: "Close \(place.name)")))
        .accessibilityIdentifier("live-place-close")
        // The mark lines up with the card's edge; the target reaches past it.
        .padding(.trailing, -14).padding(.top, -12).padding(.bottom, -12)
      }
      if onAdd != nil, let insertion {
        Text(verbatim: Self.extra(insertion)).font(.lociCaption(13)).foregroundStyle(Color.lociInk)
          .fixedSize(horizontal: false, vertical: true)
          .accessibilityIdentifier("live-place-extra")
      }
      if onAdd != nil || onStart != nil {
        AdaptiveStack(spacing: 8) {
          if let onAdd {
            Button("Add to this day", action: onAdd)
              .buttonStyle(.borderedProminent).tint(Color.lociPrimary)
              .accessibilityIdentifier("live-place-add")
          }
          if let onStart {
            Button("Start the day here", action: onStart)
              .buttonStyle(.bordered).tint(Color.lociInk)
              .accessibilityIdentifier("live-place-start")
          }
        }
        .font(.lociCaption(13).weight(.semibold))
      }
    }
    .padding(12)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Color.lociMuted, in: RoundedRectangle(cornerRadius: LociTheme.cornerRadius, style: .continuous))
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("live-place-card")
  }

  /// "Adds ~6 min walk, after Casa Milà."
  nonisolated static func extra(_ insertion: CheapestInsert) -> String {
    insertion.afterName.isEmpty
      ? String(localized: "Adds \(insertion.extra) walk.")
      : String(localized: "Adds \(insertion.extra) walk, after \(insertion.afterName).")
  }
}

/// A place's pin: smaller and quieter than a stop's lettered disc.
struct LivePlacePin: View {
  let kind: DayPlace.Kind
  var isSelected = false

  @ScaledMetric(relativeTo: .caption2) private var diameter: CGFloat = 22
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    let size = min(diameter, 34) + (isSelected ? 10 : 0)
    Image(systemName: kind.symbol)
      .font(.system(size: size * 0.46, weight: .semibold))
      .foregroundStyle(isSelected ? Color.lociPaper : kind.tint)
      .frame(width: size, height: size)
      .background(isSelected ? kind.tint : Color.lociCard, in: Circle())
      .overlay { Circle().strokeBorder(isSelected ? Color.lociPaper : kind.tint, lineWidth: isSelected ? 2 : 1) }
      .shadow(color: .black.opacity(0.16), radius: 1.5, y: 1)
      .animation(reduceMotion ? nil : LociTheme.selectionSettle, value: isSelected)
  }
}

/// "Food & sights", over the map: the search's other places, shown or not.
struct LivePlacesToggle: View {
  let isOn: Bool
  let isLoading: Bool
  let toggle: () -> Void

  var body: some View {
    Button(action: toggle) {
      HStack(spacing: 6) {
        if isLoading {
          ProgressView().controlSize(.mini).tint(isOn ? Color.lociPaper : Color.lociInk)
        } else {
          Image(systemName: "fork.knife").font(.system(size: 12, weight: .semibold)).accessibilityHidden(true)
        }
        Text("Food & sights").font(.lociCaption(13).weight(.semibold)).lineLimit(1)
      }
      .foregroundStyle(isOn ? Color.lociPaper : Color.lociInk)
      .padding(.horizontal, 12)
      .frame(minHeight: 36)
      .background(isOn ? Color.lociInk : Color.lociPaper, in: Capsule())
      .overlay { Capsule().strokeBorder(isOn ? Color.clear : Color.lociBorder) }
      .contentShape(Capsule())
    }
    .buttonStyle(.plain)
    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    .accessibilityAddTraits(isOn ? .isSelected : [])
    .accessibilityHint("Shows the other places your search found near this day")
    .accessibilityIdentifier("live-places")
  }
}

nonisolated extension DayPlace.Kind {
  var label: String {
    switch self {
    case .food: String(localized: "Food and drink")
    case .sight: String(localized: "Sight")
    case .hotel: String(localized: "Hotel")
    }
  }

  var symbol: String {
    switch self {
    case .food: "fork.knife"
    case .sight: "camera.fill"
    case .hotel: "bed.double.fill"
    }
  }
}

extension DayPlace.Kind {
  var tint: Color {
    switch self {
    case .food: .lociLantern
    case .sight: .lociHolo
    case .hotel: .lociInk
    }
  }
}
