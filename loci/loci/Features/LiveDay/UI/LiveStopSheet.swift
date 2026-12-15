import LociConnectProto
import SwiftUI

/// The three heights of the stop sheet.
nonisolated enum LiveSheetDetent: Int, CaseIterable, Sendable {
  /// The modes and the next stop: the map has the screen.
  case low
  /// Half and half.
  case mid
  /// The list has the screen; a strip of map stays for the day switcher.
  case high

  /// Its height in a space `container` tall, where `low` is what the header
  /// and the next stop need.
  /// `roomy` is for large text, where half the screen holds too little.
  func height(in container: CGFloat, low: CGFloat, roomy: Bool = false) -> CGFloat {
    switch self {
    case .low: min(low, container)
    case .mid: min(max(low + 120, container * (roomy ? 0.72 : 0.6)), container)
    case .high: max(min(low, container), container - 56)
    }
  }

  /// Where a drag that was let go at `height`, heading for `predicted`, comes
  /// to rest: the height nearest to where it was going.
  static func settling(from height: CGFloat, predicted: CGFloat, in container: CGFloat, low: CGFloat, roomy: Bool = false) -> LiveSheetDetent {
    // A flick counts for more than where the finger happened to be.
    let target = height + (predicted - height) * 0.6
    func gap(_ detent: LiveSheetDetent) -> CGFloat { abs(detent.height(in: container, low: low, roomy: roomy) - target) }
    return allCases.min { gap($0) < gap($1) } ?? .mid
  }

  var spoken: String {
    switch self {
    case .low: String(localized: "small")
    case .mid: String(localized: "half")
    case .high: String(localized: "full")
    }
  }
}

/// A sheet that lives inside the screen instead of over it, so the back
/// button, the tabs and Ask Loci stay within reach. It is dragged by its
/// header; the list under it scrolls on its own.
struct LiveSheetPanel<Header: View, Peek: View, Content: View>: View {
  @Binding var detent: LiveSheetDetent
  /// The height the panel may grow into.
  let container: CGFloat
  /// Reports the height the panel rests at, for the map to keep clear.
  var onRestingHeight: (CGFloat) -> Void = { _ in }
  @ViewBuilder let header: Header
  /// Shown under the header at the low height, in place of the list.
  @ViewBuilder let peek: Peek
  @ViewBuilder let content: Content

  @State private var lowHeight: CGFloat = 150
  @GestureState private var dragged: CGFloat = 0
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.dynamicTypeSize) private var typeSize

  private var roomy: Bool { typeSize.isAccessibilitySize }
  private var resting: CGFloat { detent.height(in: container, low: lowHeight, roomy: roomy) }

  private var height: CGFloat {
    let floor = LiveSheetDetent.low.height(in: container, low: lowHeight)
    let ceiling = LiveSheetDetent.high.height(in: container, low: lowHeight)
    return min(max(resting - dragged, floor), max(floor, ceiling))
  }

  private var showsList: Bool { height > lowHeight + 36 }

  var body: some View {
    VStack(spacing: 0) {
      VStack(spacing: 0) {
        grabber
        header
      }
      .contentShape(Rectangle())
      .gesture(drag)
      if showsList {
        content.transition(.opacity)
      } else {
        peek.contentShape(Rectangle()).gesture(drag).transition(.opacity)
        Spacer(minLength: 0)
      }
    }
    .frame(height: height, alignment: .top)
    .frame(maxWidth: .infinity)
    .clipped()
    .background {
      UnevenRoundedRectangle(topLeadingRadius: 22, topTrailingRadius: 22, style: .continuous)
        .fill(Color.lociPaper)
        .shadow(color: .black.opacity(0.16), radius: 12, y: -2)
        .ignoresSafeArea(edges: .bottom)
    }
    .background {
      // What the low height has to hold, measured off screen.
      VStack(spacing: 0) {
        grabber
        header
        peek
      }
      .fixedSize(horizontal: false, vertical: true)
      .hidden()
      .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { lowHeight = $0 }
      .accessibilityHidden(true)
    }
    .onChange(of: resting, initial: true) { _, new in onRestingHeight(new) }
    .animation(reduceMotion ? LociTheme.reducedFade : LociTheme.defaultSpring, value: detent)
    .animation(reduceMotion ? nil : LociTheme.reducedFade, value: showsList)
  }

  private var grabber: some View {
    Capsule().fill(Color.lociBorder).frame(width: 40, height: 5)
      .frame(maxWidth: .infinity).frame(height: 22)
      .contentShape(Rectangle())
      .onTapGesture { detent = detent == .high ? .mid : (detent == .mid ? .high : .mid) }
      .accessibilityElement()
      .accessibilityLabel("Stop list")
      .accessibilityValue(Text(verbatim: detent.spoken))
      .accessibilityIdentifier("live-sheet-grabber")
      .accessibilityHint("Swipe up or down to resize")
      .accessibilityAdjustableAction { direction in
        switch direction {
        case .increment: detent = LiveSheetDetent(rawValue: detent.rawValue + 1) ?? .high
        case .decrement: detent = LiveSheetDetent(rawValue: detent.rawValue - 1) ?? .low
        @unknown default: break
        }
      }
  }

  private var drag: some Gesture {
    DragGesture(minimumDistance: 8, coordinateSpace: .global)
      .updating($dragged) { value, state, _ in state = value.translation.height }
      .onEnded { value in
        let released = resting - value.translation.height
        let predicted = resting - value.predictedEndTranslation.height
        detent = LiveSheetDetent.settling(from: released, predicted: predicted, in: container, low: lowHeight, roomy: roomy)
      }
  }
}

/// The stop sheet: the modes and what is left of the day on top, then the
/// next stop when it is small, or every stop when it is not.
struct LiveStopSheet: View {
  let store: LiveDayStore
  let location: LiveDayLocation
  @Binding var selectedID: String?
  @Binding var detent: LiveSheetDetent
  let container: CGFloat
  var onRestingHeight: (CGFloat) -> Void = { _ in }
  let actions: LiveStopSheetActions
  /// A fix chosen by a link; Task 10 fills it in.
  var fixPreselect: FixPreselect?
  /// The chips took that link.
  var onFixFollowed: (() -> Void)?

  var body: some View {
    LiveSheetPanel(detent: $detent, container: container, onRestingHeight: onRestingHeight) {
      VStack(alignment: .leading, spacing: 8) {
        ModeTabs(modes: store.modes, selected: store.mode, total: { ModeTotal.of($0, in: store) }) { mode in
          store.setMode(mode)
          LiveDayAnalytics.modeChanged(mode)
        }
        Text(verbatim: summary).lociCoordStyle(10, relativeTo: .caption).padding(.horizontal, 4)
          // One line at any text size: it shrinks to fit rather than take the map's room.
          .lineLimit(1).minimumScaleFactor(0.5)
          .accessibilityIdentifier("live-summary")
        // The gate inside the chips is the only "today" decision: they show for today's role, else nothing.
        if let day = store.trip.days.first(where: { $0.id == store.dayID }) {
          FixDayChips(trip: store.trip, day: day, host: FixDayHost(store: store), preselect: fixPreselect, onFollowed: onFixFollowed)
        }
      }
      .padding(.horizontal, LociTheme.defaultPadding)
      .padding(.bottom, 8)
    } peek: {
      Group {
        if let place = store.place(pin: selectedID) {
          placeCard(place)
        } else {
          LiveNextStop(store: store, selectedID: $selectedID)
        }
      }
      .padding(.horizontal, LociTheme.defaultPadding)
      .padding(.bottom, 10)
    } content: {
      if let place = store.place(pin: selectedID) {
        placeCard(place).padding(.horizontal, LociTheme.defaultPadding).padding(.bottom, 8)
      }
      LiveStopList(store: store, location: location, selectedID: $selectedID, actions: actions)
    }
  }

  private func placeCard(_ place: DayPlace) -> some View {
    LivePlaceCard(
      place: place,
      insertion: store.insertion(of: place),
      onAdd: store.canReorder ? { actions.addPlace(place) } : nil,
      onStart: place.kind == .hotel ? { actions.startAtPlace(place) } : nil,
      onClose: { selectedID = nil }
    )
  }

  /// "3 stops left · 4.2 km", or what there is to say instead.
  private var summary: String {
    let stops = store.stops
    guard !stops.isEmpty else { return String(localized: "No stops yet") }
    let open = stops.filter { $0.status == .open }.count
    guard open > 0 else { return String(localized: "Day done · \(stops.count) of \(stops.count)") }
    let left = String(AttributedString(localized: "^[\(open) stop](inflect: true) left").characters)
    guard let totals = store.totals(for: store.mode) else { return left }
    return "\(left) · \(LiveDayFormat.distance(totals.meters))"
  }
}

/// The small sheet's one line: the stop the route goes to next, with its tick.
private struct LiveNextStop: View {
  let store: LiveDayStore
  @Binding var selectedID: String?

  var body: some View {
    let stops = store.stops
    if let leg = store.route.first, let index = stops.firstIndex(where: { $0.id == leg.plan.toStopID }) {
      let stop = stops[index]
      HStack(spacing: 10) {
        LiveStopBadge(letter: LiveDayFormat.letter(index), role: .next, isDoubtful: stop.isDoubtful)
        VStack(alignment: .leading, spacing: 2) {
          Text(verbatim: [String(localized: "Next"), LiveDayFormat.leg(leg.route) ?? "…"].joined(separator: " · "))
            .font(.lociCoord(10, relativeTo: .caption)).textCase(.uppercase).tracking(0.8).foregroundStyle(Color.lociPrimary)
          Text(verbatim: stop.name).font(.lociHeadline(16)).foregroundStyle(Color.lociInk).lineLimit(2).multilineTextAlignment(.leading)
        }
        Spacer(minLength: 4)
        if store.canEdit {
          Button {
            Task { await store.mark(stopID: stop.id, .done) }
            LiveDayAnalytics.marked(.done)
          } label: {
            Image(systemName: "circle").font(.system(size: 26)).foregroundStyle(Color.lociPrimary)
              .frame(width: LociTheme.minTapTarget, height: LociTheme.minTapTarget)
              .contentShape(Rectangle())
          }
          .buttonStyle(.borderless)
          .accessibilityLabel(Text(verbatim: String(localized: "Mark \(stop.name) done")))
          .accessibilityIdentifier("live-next-tick")
        }
      }
      .contentShape(Rectangle())
      .onTapGesture { selectedID = stop.id }
      .accessibilityElement(children: .contain)
    } else {
      Text(verbatim: quiet).font(.lociBody(15)).foregroundStyle(Color.lociMutedInk)
        .frame(maxWidth: .infinity, minHeight: LociTheme.minTapTarget, alignment: .leading)
    }
  }

  private var quiet: String {
    if store.stops.isEmpty { return String(localized: "No stops on this day yet.") }
    if store.model?.isAllDone == true { return String(localized: "Day done. Every stop is ticked or skipped.") }
    return String(localized: "No route to draw for these stops.")
  }
}

/// What the sheet asks of the screen around it.
struct LiveStopSheetActions {
  var changeStart: () -> Void = {}
  var allowLocation: () -> Void = {}
  var addStop: () -> Void = {}
  var walk: (() -> Void)?
  var openOverview: (() -> Void)?
  var openAppleMaps: (() -> Void)?
  var openGoogleMaps: (() -> Void)?
  var selectDay: (String) -> Void = { _ in }
  var addPlace: (DayPlace) -> Void = { _ in }
  var startAtPlace: (DayPlace) -> Void = { _ in }
}

/// The list in the sheet: where the route starts, then a row per stop of the
/// day in order, each with the leg that leads to it.
struct LiveStopList: View {
  let store: LiveDayStore
  let location: LiveDayLocation
  @Binding var selectedID: String?
  let actions: LiveStopSheetActions

  /// The done and skipped stops are folded into one line until asked for.
  @State private var showsFolded = false

  var body: some View {
    let stops = store.stops
    let letters = Dictionary(stops.enumerated().map { ($1.id, LiveDayFormat.letter($0)) }) { first, _ in first }
    let legs = Dictionary(store.route.map { ($0.plan.toStopID, $0) }) { first, _ in first }
    let nextID = store.plan.first?.toStopID
    let open = store.openStops
    let folded = store.foldedStops
    // With nothing left to see, the day is its ticked stops: show them.
    let unfolded = showsFolded || open.isEmpty
    ScrollViewReader { proxy in
      List {
        LiveDayBanners(store: store, actions: actions)
        if store.mode == .transit { LiveHandoffRow(store: store, actions: actions, isTransit: true) }
        if !folded.isEmpty {
          if !open.isEmpty { LiveFoldLine(stops: folded, isOpen: unfolded) { showsFolded.toggle() }.liveRow() }
          if unfolded {
            // Dimmed, and outside the rows that move: they can be un-ticked, not dragged.
            ForEach(folded) { stop in
              row(stop, letter: letters[stop.id] ?? "", nextID: nextID, leg: nil, actions: foldedActions(stop))
            }
          }
        }
        // The start is the first row: the leg under it leads to the next open stop.
        FromRow(
          origin: store.origin,
          access: location.access,
          isAsking: location.isAsking,
          onChange: actions.changeStart,
          onAllow: actions.allowLocation
        )
        .liveRow()
        ForEach(Array(open.enumerated()), id: \.element.id) { index, stop in
          row(stop, letter: letters[stop.id] ?? "", nextID: nextID, leg: legs[stop.id], actions: rowActions(stop, index: index, count: open.count))
            .moveDisabled(!store.canReorder || ReorderQueue.isBeingAdded(stop.id))
        }
        .onMove { source, destination in
          store.moveOpen(fromOffsets: source, toOffset: destination)
          LiveDayAnalytics.edited("move", method: "drag")
        }
        if store.canReorder {
          Button(action: actions.addStop) {
            Label("Add a stop", systemImage: "plus").font(.lociHeadline(15)).foregroundStyle(Color.lociInk)
              .frame(maxWidth: .infinity, minHeight: LociTheme.minTapTarget, alignment: .leading)
              .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .accessibilityIdentifier("live-add-stop")
          .liveRow()
        }
        LiveBestOrder(store: store)
        if store.mode != .transit { LiveHandoffRow(store: store, actions: actions, isTransit: false) }
        if let walk = actions.walk, !store.destinations.isEmpty {
          Button(action: walk) {
            Label("Walk this day", systemImage: "figure.walk").font(.lociHeadline(15)).foregroundStyle(Color.lociInk)
              .frame(maxWidth: .infinity, minHeight: LociTheme.minTapTarget, alignment: .leading)
              .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .accessibilityIdentifier("live-walk")
          .liveRow()
        }
      }
      .listStyle(.plain)
      .accessibilityIdentifier("live-stop-list")
      .scrollContentBackground(.hidden)
      // The last row rests clear of the fade above the tab bar.
      .contentMargins(.bottom, 24, for: .scrollContent)
      .environment(\.defaultMinListRowHeight, 0)
      // The system's own handle: a row is picked up at once, without a long press.
      .environment(\.editMode, .constant(store.canReorder ? .active : .inactive))
      // The first edit after an AI edit ends its rings, here as on Overview.
      .onChange(of: store.trip.version, initial: true) { _, version in
        TripEditHighlights.shared.clearIfEdited(tripID: store.trip.id, shownVersion: version)
      }
      .onChange(of: selectedID) { _, id in
        guard let id else { return }
        // A ticked stop picked on the map: unfold so its row is there to show.
        if folded.contains(where: { $0.id == id }) { showsFolded = true }
        withAnimation(LociTheme.selectionSettle) { proxy.scrollTo(id, anchor: .center) }
      }
    }
  }

  private func row(_ stop: LiveStop, letter: String, nextID: String?, leg: LiveDayStore.Leg?, actions: LiveStopActions) -> some View {
    LiveStopRow(
      stop: stop,
      letter: letter,
      role: LiveDayPin.role(of: stop, nextID: nextID),
      leg: leg,
      isSelected: stop.id == selectedID,
      isBeingAdded: ReorderQueue.isBeingAdded(stop.id),
      highlight: TripEditHighlights.shared.kind(tripID: store.trip.id, stopID: stop.id),
      actions: actions
    )
    .liveRow(isSelected: stop.id == selectedID)
    .id(stop.id)
  }

  /// A ticked stop can be brought back or removed; it is not part of the order to drag.
  private func foldedActions(_ stop: LiveStop) -> LiveStopActions {
    var row = LiveStopActions(select: { selectedID = selectedID == stop.id ? nil : stop.id })
    if store.canEdit {
      row.mark = { status in
        Task { await store.mark(stopID: stop.id, status) }
        LiveDayAnalytics.marked(status)
      }
    }
    if store.canReorder {
      row.remove = {
        store.remove(stopID: stop.id)
        LiveDayAnalytics.edited("remove")
      }
    }
    return row
  }

  private func rowActions(_ stop: LiveStop, index: Int, count: Int) -> LiveStopActions {
    var row = LiveStopActions(select: { selectedID = selectedID == stop.id ? nil : stop.id })
    row.startHere = {
      store.setOrigin(.stop(id: stop.id))
      LiveDayAnalytics.startChanged(.stop(id: stop.id))
    }
    if store.canEdit {
      row.mark = { status in
        Task { await store.mark(stopID: stop.id, status) }
        LiveDayAnalytics.marked(status)
      }
    }
    guard store.canReorder else { return row }
    if store.canLock {
      row.lock = { locked in
        store.setLocked(stop.id, locked)
        LiveDayAnalytics.edited(locked ? "lock" : "unlock")
      }
    }
    row.remove = {
      store.remove(stopID: stop.id)
      LiveDayAnalytics.edited("remove")
    }
    if index > 0 {
      row.moveUp = {
        store.dropAmongOpen(stopID: stop.id, toIndex: index - 1)
        LiveDayAnalytics.edited("move", method: "keyboard")
      }
    }
    if index < count - 1 {
      row.moveDown = {
        store.dropAmongOpen(stopID: stop.id, toIndex: index + 1)
        LiveDayAnalytics.edited("move", method: "keyboard")
      }
    }
    row.days = store.trip.days.filter { $0.id != store.dayID }.map { ($0.id, String(localized: "Day \($0.dayNumber)")) }
    row.moveToDay = { dayID in
      store.moveStop(stop.id, toDayID: dayID)
      LiveDayAnalytics.edited("move_day", method: "menu")
    }
    return row
  }
}

/// "2 done, 1 skipped": the stops already dealt with, in one line.
struct LiveFoldLine: View {
  let stops: [LiveStop]
  let isOpen: Bool
  let toggle: () -> Void

  var body: some View {
    Button(action: toggle) {
      HStack(spacing: 10) {
        Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(Color.lociMutedInk)
          .frame(width: 26, height: 26)
          .overlay { Circle().strokeBorder(Color.lociBorder) }
        Text(verbatim: Self.text(stops)).font(.lociCaption(13)).foregroundStyle(Color.lociMutedInk)
        Spacer(minLength: 4)
        Image(systemName: isOpen ? "chevron.up" : "chevron.down").font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.lociMutedInk)
      }
      .frame(minHeight: 32)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(Text(verbatim: Self.text(stops)))
    .accessibilityValue(isOpen ? "Shown" : "Hidden")
    .accessibilityHint("Shows or hides the stops already dealt with")
    .accessibilityIdentifier("live-fold")
  }

  /// "1 done", "2 done, 1 skipped", "1 skipped".
  nonisolated static func text(_ stops: [LiveStop]) -> String {
    let done = stops.filter { $0.status == .done }.count
    let skipped = stops.filter { $0.status == .skipped }.count
    var parts: [String] = []
    if done > 0 { parts.append(String(localized: "\(done) done")) }
    if skipped > 0 { parts.append(String(localized: "\(skipped) skipped")) }
    return parts.joined(separator: ", ")
  }
}

/// What the day needs said before its stops: a save that did not stick, no
/// network, someone else's trip, nothing to route, or a day that is done.
private struct LiveDayBanners: View {
  let store: LiveDayStore
  let actions: LiveStopSheetActions

  var body: some View {
    if let notice = store.notice {
      banner(notice, symbol: "exclamationmark.circle", tint: .lociLantern) {
        Button("OK") { store.clearNotice() }
      }
    }
    if store.isOffline {
      banner(
        String(localized: "You're offline. Times are estimates, and your ticks are kept and sent later. Reordering is off."),
        symbol: "wifi.slash",
        tint: .lociMutedInk
      ) {
        Button("Try again") { Task { await store.reload() } }
      }
    }
    if !store.canEdit {
      banner(String(localized: "You're following this trip. Only its owner can change it."), symbol: "eye", tint: .lociMutedInk) { EmptyView() }
    }
    if store.stops.isEmpty {
      banner(String(localized: "No stops on this day yet."), symbol: "mappin.slash", tint: .lociMutedInk) {
        if let openOverview = actions.openOverview { Button("Overview", action: openOverview) }
      }
    } else if store.model?.isAllDone == true {
      banner(String(localized: "Day done. Every stop is ticked or skipped."), symbol: "checkmark.seal.fill", tint: .lociSuccess) {
        if let next = nextDay { Button(next.title) { actions.selectDay(next.id) } }
      }
    } else if store.stops.allSatisfy({ $0.place == nil }) {
      let text = String(localized: "None of these stops has a position yet, so there is no route to draw.")
      banner(text, symbol: "mappin.slash", tint: .lociMutedInk) { EmptyView() }
    }
  }

  private var nextDay: (id: String, title: String)? {
    let days = store.trip.days.sorted { $0.dayNumber < $1.dayNumber }
    guard let index = days.firstIndex(where: { $0.id == store.dayID }), days.indices.contains(index + 1) else { return nil }
    let next = days[index + 1]
    return (next.id, String(localized: "Day \(next.dayNumber)"))
  }

  private func banner<Trailing: View>(_ text: String, symbol: String, tint: Color, @ViewBuilder trailing: () -> Trailing) -> some View {
    AdaptiveStack(alignment: .center, spacing: 10) {
      Label {
        Text(verbatim: text).font(.lociCaption(13)).foregroundStyle(Color.lociInk)
      } icon: {
        Image(systemName: symbol).foregroundStyle(tint)
      }
      Spacer(minLength: 0)
      trailing().font(.lociCaption(13).weight(.semibold)).buttonStyle(.borderless).tint(Color.lociInk)
    }
    .padding(.horizontal, 12).padding(.vertical, 10)
    .background(Color.lociMuted, in: RoundedRectangle(cornerRadius: LociTheme.cornerRadius, style: .continuous))
    .listRowInsets(EdgeInsets(top: 4, leading: LociTheme.defaultPadding, bottom: 4, trailing: LociTheme.defaultPadding))
    .listRowSeparator(.hidden)
    .listRowBackground(Color.clear)
  }
}

/// The rest of the day in a maps app. Transit has no line here, so there the
/// hand-off is the route.
private struct LiveHandoffRow: View {
  let store: LiveDayStore
  let actions: LiveStopSheetActions
  let isTransit: Bool

  var body: some View {
    let google = store.googleLink(surface: .mobileBrowser)
    if google != nil || store.appleRoute() != nil {
      VStack(alignment: .leading, spacing: 6) {
        if isTransit {
          Text("Transit lines aren't drawn here. Open the next leg in a maps app.")
            .font(.lociCaption(13)).foregroundStyle(Color.lociInk)
        }
        AdaptiveStack(spacing: 8) {
          if store.appleRoute() != nil, let open = actions.openAppleMaps {
            Button("Apple Maps", systemImage: "arrow.up.right", action: open)
          }
          if google != nil, let open = actions.openGoogleMaps {
            Button("Google Maps", systemImage: "arrow.up.right", action: open)
          }
        }
        .font(.lociCaption(13).weight(.semibold))
        .buttonStyle(.bordered).tint(Color.lociInk).foregroundStyle(Color.lociInk)
        if let note = google?.note, !isTransit {
          Text(verbatim: String(localized: "Google Maps: \(note)")).font(.lociCaption(12)).foregroundStyle(Color.lociMutedInk)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .liveRow()
    }
  }
}

extension View {
  /// A row of the stop sheet: paper, no separator, the app's side padding.
  func liveRow(isSelected: Bool = false) -> some View {
    listRowInsets(EdgeInsets(top: 4, leading: LociTheme.defaultPadding, bottom: 4, trailing: LociTheme.defaultPadding))
      .listRowSeparator(.hidden)
      .listRowBackground(isSelected ? Color.lociSage : Color.clear)
  }
}
