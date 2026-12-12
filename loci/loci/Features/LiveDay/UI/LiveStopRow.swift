import SwiftUI

/// What a row can do. Nil leaves the action out: a viewer has no tick, the
/// first row has no "move up".
struct LiveStopActions {
  var select: () -> Void = {}
  var mark: ((LiveStopStatus) -> Void)?
  var remove: (() -> Void)?
  var moveUp: (() -> Void)?
  var moveDown: (() -> Void)?
  /// The trip's other days, to send the stop to.
  var days: [(id: String, title: String)] = []
  var moveToDay: ((String) -> Void)?
  var startHere: (() -> Void)?
  /// Locks the stop in its place (true) or lets it go (false).
  var lock: ((Bool) -> Void)?
}

/// One stop of the day: the leg that leads to it, its name, and its tick.
/// Dense on purpose, and calm: only the next stop takes the strong colour.
struct LiveStopRow: View {
  let stop: LiveStop
  let letter: String
  let role: LiveStopRole
  /// The leg that ends here. Nil when the route does not come this way.
  let leg: LiveDayStore.Leg?
  var isSelected = false
  /// Still on its way to the server: shown, not yet touchable.
  var isBeingAdded = false
  /// A ring for a stop an AI edit added or changed (`TripEditHighlights`).
  var highlight: StopHighlight?
  let actions: LiveStopActions

  @Environment(\.dynamicTypeSize) private var typeSize

  var body: some View {
    let isLarge = typeSize.isAccessibilitySize
    HStack(alignment: isLarge ? .top : .center, spacing: isLarge ? 6 : 10) {
      HStack(alignment: isLarge ? .top : .center, spacing: 10) {
        LiveStopBadge(letter: letter, role: role, isDoubtful: stop.isDoubtful)
        words
        Spacer(minLength: 0)
      }
      // One thing to VoiceOver: what the stop is, with everything it can do
      // as actions. The tick and the menu beside it stay reachable by touch.
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(Text(verbatim: spoken))
      .accessibilityValue(Text(verbatim: letter))
      .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
      .accessibilityAction(.default, actions.select)
      .accessibilityActions { spokenActions }
      .accessibilityIdentifier("live-stop-\(stop.id)")
      // Large text: the tick stays beside the name, the menu goes under it.
      if isLarge {
        VStack(spacing: 0) { controls }
      } else {
        controls
      }
    }
    .padding(.vertical, 4)
    .overlay {
      if let highlight {
        RoundedRectangle(cornerRadius: LociTheme.cornerRadius).strokeBorder(highlight.ringColor, lineWidth: 2).padding(-4)
      }
    }
    .contentShape(Rectangle())
    .onTapGesture(perform: actions.select)
    .opacity(isBeingAdded ? 0.55 : 1)
    .accessibilityElement(children: .contain)
  }

  // MARK: Pieces

  private var words: some View {
    VStack(alignment: .leading, spacing: 2) {
      if let line = legLine {
        // The arrow is part of the line, so it wraps with it.
        Text("\(Image(systemName: isLegDashed ? "ellipsis" : "arrow.down")) \(line)")
          .font(.lociCoord(10, relativeTo: .caption)).textCase(.uppercase).tracking(0.8)
          .foregroundStyle(role == .next ? Color.lociPrimary : Color.lociMutedInk)
          // Second to the name: it grows less, so it keeps to one line.
          .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
          // The symbols would be read out ("More 1 h 06"); the note says why a leg is dashed.
          .accessibilityLabel(Text(verbatim: line))
      }
      name
        .font(.lociHeadline(16))
        .foregroundStyle(isFaded ? Color.lociMutedInk : Color.lociInk)
        .strikethrough(stop.status == .done, color: Color.lociMutedInk)
        .multilineTextAlignment(.leading)
        .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
      if let note {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
          // The colour is on the symbol: small amber words are too faint on paper.
          if isDoubtNoted { Image(systemName: "exclamationmark.circle").foregroundStyle(Color.lociLantern).accessibilityHidden(true) }
          Text(verbatim: note).foregroundStyle(isDoubtNoted ? Color.lociInk : Color.lociMutedInk)
        }
        .font(.lociCaption(12))
      }
    }
  }

  /// The name, with a lock before it when the stop keeps its place. The lock
  /// is part of the text, so it wraps with the name.
  private var name: Text {
    guard stop.isLocked, stop.status == .open else { return Text(verbatim: stop.name) }
    let lock = Text(Image(systemName: "lock.fill")).font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.lociMutedInk)
    return Text("\(lock) \(stop.name)")
  }

  @ViewBuilder private var controls: some View {
    if let mark = actions.mark, !isBeingAdded {
      Button {
        mark(stop.status == .open ? .done : .open)
      } label: {
        Image(systemName: tickSymbol)
          .font(.system(size: 26, weight: .regular))
          .foregroundStyle(tickColor)
          .frame(width: LociTheme.minTapTarget, height: LociTheme.minTapTarget)
          .contentShape(Rectangle())
      }
      .buttonStyle(.borderless)
      .accessibilityLabel(Text(verbatim: tickLabel))
      .accessibilityIdentifier("live-tick-\(stop.id)")
    } else if stop.status != .open {
      Image(systemName: tickSymbol).font(.system(size: 22)).foregroundStyle(Color.lociMutedInk)
        .frame(width: LociTheme.minTapTarget, height: LociTheme.minTapTarget)
        .accessibilityHidden(true)
    }
    if hasMenu, !isBeingAdded {
      Menu {
        menuItems
      } label: {
        Image(systemName: "ellipsis")
          .font(.system(size: 16, weight: .semibold)).foregroundStyle(Color.lociMutedInk)
          .frame(width: LociTheme.minTapTarget, height: LociTheme.minTapTarget)
          .contentShape(Rectangle())
      }
      .buttonStyle(.borderless)
      .accessibilityLabel(Text(verbatim: String(localized: "More for \(stop.name)")))
      .accessibilityIdentifier("live-menu-\(stop.id)")
    }
  }

  @ViewBuilder private var menuItems: some View {
    if let mark = actions.mark {
      if stop.status == .skipped {
        Button("Bring back", systemImage: "arrow.uturn.backward") { mark(.open) }
      } else {
        Button("Skip", systemImage: "forward.end") { mark(.skipped) }
      }
    }
    if let lock = actions.lock, stop.status == .open {
      if stop.isLocked {
        Button("Unlock its place", systemImage: "lock.open") { lock(false) }
      } else {
        Button("Lock its place", systemImage: "lock") { lock(true) }
      }
    }
    if let startHere = actions.startHere, stop.coordinate != nil {
      Button("Start the route here", systemImage: "flag", action: startHere)
    }
    if let moveToDay = actions.moveToDay, !actions.days.isEmpty {
      Menu("Move to another day", systemImage: "calendar") {
        ForEach(actions.days, id: \.id) { day in Button(day.title) { moveToDay(day.id) } }
      }
    }
    if let remove = actions.remove {
      Button("Remove from the day", systemImage: "trash", role: .destructive, action: remove)
    }
  }

  @ViewBuilder private var spokenActions: some View {
    if let mark = actions.mark, !isBeingAdded {
      switch stop.status {
      case .open:
        Button("Done") { mark(.done) }
        Button("Skip") { mark(.skipped) }
      case .done:
        Button("Not done") { mark(.open) }
      case .skipped:
        Button("Bring back") { mark(.open) }
      }
    }
    if let lock = actions.lock, stop.status == .open {
      Button(stop.isLocked ? LocalizedStringKey("Unlock its place") : "Lock its place") { lock(!stop.isLocked) }
    }
    if let moveUp = actions.moveUp { Button("Move up", action: moveUp) }
    if let moveDown = actions.moveDown { Button("Move down", action: moveDown) }
    if let startHere = actions.startHere, stop.coordinate != nil { Button("Start the route here", action: startHere) }
    if let moveToDay = actions.moveToDay {
      ForEach(actions.days, id: \.id) { day in Button("Move to \(day.title)") { moveToDay(day.id) } }
    }
    if let remove = actions.remove { Button("Remove from the day", role: .destructive, action: remove) }
  }

  // MARK: Words

  private var hasMenu: Bool {
    actions.mark != nil || actions.remove != nil || actions.moveToDay != nil || actions.lock != nil
      || (actions.startHere != nil && stop.coordinate != nil)
  }

  private var isFaded: Bool { stop.status != .open || isBeingAdded }

  private var isLegDashed: Bool { leg.map(LiveDayMapContent.isDashed) ?? false }

  private var legLine: String? {
    guard let leg else { return nil }
    return LiveDayFormat.leg(leg.route) ?? "…"
  }

  /// The note says the position could not be checked.
  private var isDoubtNoted: Bool { stop.isDoubtful && stop.status == .open && stop.place != nil && !isBeingAdded }

  /// One quiet line under the name, for whatever most needs saying.
  private var note: String? {
    if isBeingAdded { return String(localized: "Adding…") }
    switch stop.status {
    case .done: return nil
    case .skipped: return String(localized: "Skipped")
    case .open:
      if stop.place == nil { return String(localized: "No position yet, so it's not on the route") }
      return stop.isDoubtful ? LiveRoute.doubtfulLabel : nil
    }
  }

  private var tickSymbol: String {
    switch stop.status {
    case .open: "circle"
    case .done: "checkmark.circle.fill"
    case .skipped: "forward.end.circle"
    }
  }

  private var tickLabel: String {
    switch stop.status {
    case .open: String(localized: "Mark \(stop.name) done")
    case .done: String(localized: "Mark \(stop.name) not done")
    case .skipped: String(localized: "Bring \(stop.name) back")
    }
  }

  private var tickColor: Color {
    switch stop.status {
    case .open: role == .next ? .lociPrimary : .lociMutedInk
    case .done: .lociSuccess
    case .skipped: .lociMutedInk
    }
  }

  /// "B, Casa Milà, next stop, 12 minutes, 850 m."
  private var spoken: String {
    var parts = [String(localized: "Stop \(letter)"), stop.name]
    switch stop.status {
    case .done: parts.append(String(localized: "done"))
    case .skipped: parts.append(String(localized: "skipped"))
    case .open:
      if role == .next { parts.append(String(localized: "next stop")) }
      if stop.isLocked { parts.append(String(localized: "locked in place")) }
    }
    if let route = leg?.route {
      if let time = LiveDayFormat.spokenDuration(route.seconds, isEstimate: route.isEstimate) { parts.append(time) }
      parts.append(LiveDayFormat.distance(route.meters))
    }
    if let note { parts.append(note) }
    if let highlight { parts.append(highlight.spoken) }
    return parts.joined(separator: ", ")
  }
}
