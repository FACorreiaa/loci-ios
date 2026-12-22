import SwiftUI
import UIKit

extension OriginChoice {
  var symbol: String {
    switch self {
    case .myLocation: "location.fill"
    case .hotel: "bed.double.fill"
    case .stop: "mappin.circle.fill"
    case .place: "magnifyingglass"
    case .mapPoint: "mappin.and.ellipse"
    }
  }
}

/// Where the route starts, and the way to change it. When the traveller asked
/// for their location and did not get it, it says why; when the app has never
/// asked for location, this is the one place that offers to.
struct FromRow: View {
  let origin: ResolvedOrigin?
  let access: LocationAccess
  var isAsking = false
  let onChange: () -> Void
  let onAllow: () -> Void

  @Environment(\.dynamicTypeSize) private var typeSize

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 6) {
        Button(action: onChange) {
          HStack(spacing: 10) {
            Image(systemName: origin?.choice.symbol ?? "location.slash")
              .font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.lociInk)
              .frame(width: 26, height: 26)
              .background(Color.lociMuted, in: Circle())
              .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
              Text("Start").lociCoordStyle(10, relativeTo: .caption).lineLimit(1)
              Text(verbatim: origin?.name ?? String(localized: "Choose a start"))
                .font(.lociHeadline(15)).foregroundStyle(Color.lociInk).multilineTextAlignment(.leading)
            }
            Spacer(minLength: 8)
            // With the offer beside it, the offer is the row's trailing mark.
            if access != .undetermined {
              Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.lociMutedInk)
                .accessibilityHidden(true)
            }
          }
          .frame(minHeight: LociTheme.minTapTarget)
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: String(localized: "Route starts from \(origin?.name ?? String(localized: "nowhere yet"))")))
        .accessibilityHint("Changes where the route starts")
        .accessibilityIdentifier("live-start")

        // The one place that offers to ask for location, in the row it changes.
        if access == .undetermined {
          Button(action: onAllow) {
            HStack(spacing: 5) {
              Image(systemName: "location")
              if !typeSize.isAccessibilitySize { Text(isAsking ? "Asking…" : "Use my location").lineLimit(1) }
            }
            .font(.lociCaption(13).weight(.semibold)).foregroundStyle(Color.lociInk)
            .padding(.horizontal, 12)
            .frame(minWidth: LociTheme.minTapTarget, minHeight: 34)
            .background(Color.lociMuted, in: Capsule())
            .frame(minHeight: LociTheme.minTapTarget)
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain).disabled(isAsking)
          .accessibilityLabel("Start from where I am")
          .accessibilityHint("Asks to use your location")
          .accessibilityIdentifier("live-start-allow")
        }
      }

      if let fallback = origin?.fallback {
        Label {
          Text(verbatim: fallback.message).foregroundStyle(Color.lociInk)
        } icon: {
          Image(systemName: "info.circle").foregroundStyle(Color.lociLantern)
        }
        .font(.lociCaption(12))
      }
      if access == .denied, origin?.fallback == .denied, let url = URL(string: UIApplication.openSettingsURLString) {
        Link(destination: url) {
          Label("Turn on location in Settings", systemImage: "gear").font(.lociCaption(13).weight(.semibold))
            .frame(minHeight: LociTheme.minTapTarget)
        }
        .tint(Color.lociInk)
      }
    }
  }
}

/// The start picker: automatic, my location, the hotel, a stop of the day, a
/// searched place, or a point on the map.
struct OriginPicker: View {
  let store: LiveDayStore
  let access: LocationAccess
  let onChoose: (OriginChoice?) -> Void
  let onSearch: () -> Void
  let onPickOnMap: () -> Void

  @Environment(\.dismiss) private var dismiss

  var body: some View {
    NavigationStack {
      List {
        Section {
          row(nil, title: String(localized: "Automatic"), detail: automaticDetail, symbol: "sparkles")
          row(.myLocation, title: String(localized: "My location"), detail: myLocationDetail, symbol: OriginChoice.myLocation.symbol)
          if let hotel = store.model?.hotel {
            let name = hotel.name.isEmpty ? String(localized: "Hotel") : hotel.name
            row(.hotel, title: name, detail: String(localized: "Your stay"), symbol: OriginChoice.hotel.symbol)
          }
        }
        let stops = Array(store.stops.enumerated()).filter { $0.element.coordinate != nil }
        if !stops.isEmpty {
          Section {
            ForEach(stops, id: \.element.id) { index, stop in
              row(.stop(id: stop.id), title: stop.name, detail: nil, symbol: nil, letter: LiveDayFormat.letter(index))
            }
          } header: {
            header("A stop of the day")
          }
        }
        Section {
          action(String(localized: "Search for a place"), symbol: "magnifyingglass", perform: onSearch)
          action(String(localized: "Pick a point on the map"), symbol: "mappin.and.ellipse", perform: onPickOnMap)
            .accessibilityIdentifier("live-origin-pick-on-map")
          if let chosen = store.chosenOrigin, isElsewhere(chosen), let origin = store.origin, origin.choice == chosen {
            row(chosen, title: origin.name, detail: String(localized: "Chosen for this day"), symbol: chosen.symbol)
          }
        } header: {
          header("Somewhere else")
        }
      }
      .accessibilityIdentifier("live-origin-list")
      .listStyle(.insetGrouped).scrollContentBackground(.hidden)
      .background(Color.lociPaper.ignoresSafeArea())
      .navigationTitle("Start from").navigationBarTitleDisplayMode(.inline)
      .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.tint(Color.lociInk) } }
    }
  }

  /// The system's header grey is too faint on paper.
  private func header(_ title: LocalizedStringKey) -> some View {
    Text(title).font(.lociCaption(13)).foregroundStyle(Color.lociMutedInk)
      // Takes the lines it needs at large text sizes.
      .fixedSize(horizontal: false, vertical: true)
  }

  private func row(_ choice: OriginChoice?, title: String, detail: String?, symbol: String?, letter: String? = nil) -> some View {
    let isChosen = store.chosenOrigin == choice
    return Button {
      onChoose(choice)
      dismiss()
    } label: {
      HStack(spacing: 12) {
        if let letter {
          LiveStopBadge(letter: letter, role: .upcoming)
        } else if let symbol {
          Image(systemName: symbol).font(.system(size: 14, weight: .semibold)).foregroundStyle(Color.lociInk).frame(width: 26)
            .accessibilityHidden(true)
        }
        VStack(alignment: .leading, spacing: 2) {
          Text(verbatim: title).font(.lociBody(16)).foregroundStyle(Color.lociInk).multilineTextAlignment(.leading)
          if let detail { Text(verbatim: detail).font(.lociCaption(12)).foregroundStyle(Color.lociMutedInk).multilineTextAlignment(.leading) }
        }
        Spacer(minLength: 8)
        if isChosen { Image(systemName: "checkmark").font(.system(size: 14, weight: .semibold)).foregroundStyle(Color.lociPrimary) }
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .listRowBackground(Color.lociCard)
    // The letter is drawn, not read: say it with the name.
    .accessibilityLabel(Text(verbatim: [letter.map { String(localized: "Stop \($0)") }, title, detail].compactMap(\.self).joined(separator: ", ")))
    .accessibilityAddTraits(isChosen ? .isSelected : [])
    .accessibilityIdentifier("live-origin-\(Self.identifier(choice))")
  }

  private func action(_ title: String, symbol: String, perform: @escaping () -> Void) -> some View {
    Button {
      dismiss()
      perform()
    } label: {
      HStack(spacing: 12) {
        Image(systemName: symbol).font(.system(size: 14, weight: .semibold)).foregroundStyle(Color.lociInk).frame(width: 26)
          .accessibilityHidden(true)
        Text(verbatim: title).font(.lociBody(16)).foregroundStyle(Color.lociInk)
        Spacer(minLength: 8)
        Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.lociMutedInk)
          .accessibilityHidden(true)
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .listRowBackground(Color.lociCard)
  }

  private static func identifier(_ choice: OriginChoice?) -> String {
    switch choice {
    case nil: "automatic"
    case .myLocation: "my-location"
    case .hotel: "hotel"
    case .stop(let id): "stop-\(id)"
    case .place: "place"
    case .mapPoint: "map-point"
    }
  }

  private func isElsewhere(_ choice: OriginChoice) -> Bool {
    switch choice {
    case .place, .mapPoint: true
    case .myLocation, .hotel, .stop: false
    }
  }

  /// What "automatic" comes to right now.
  private var automaticDetail: String {
    guard let model = store.model,
      let start = OriginPolicy.resolve(explicit: nil, location: store.location, hotel: model.hotel, stops: model.stops)
    else { return String(localized: "Your location when you're near, else the hotel") }
    return String(localized: "Now: \(start.name)")
  }

  private var myLocationDetail: String? {
    if access == .undetermined { return String(localized: "Lugarly will ask to use your location") }
    switch OriginPolicy.myLocation(store.location, stops: store.stops).fallback {
    case .denied: return String(localized: "Location is off")
    case .farAway: return String(localized: "Too far from today's stops")
    case .locating: return String(localized: "Finding you…")
    case nil: return nil
    }
  }
}
