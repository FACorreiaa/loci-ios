import CoreLocation
import LociConnectProto
import SwiftProtobuf
import SwiftUI

/// "Fix my day": four chips under today's plan, and the one line or result
/// row its last run left. Hidden unless `FixDayGate` gives a role.
struct FixDayChips: View {
  let trip: Loci_Trip_TripDraft
  let day: Loci_Trip_TripDay
  let host: FixDayHost
  let preselect: FixPreselect?
  /// The chips took `preselect`: the screen lets it go, so a new mount does not apply it again.
  var onFollowed: (() -> Void)?
  private let controller: FixDayController?
  private let switchOn: () -> Bool

  init(trip: Loci_Trip_TripDraft, day: Loci_Trip_TripDay, host: FixDayHost, preselect: FixPreselect? = nil, onFollowed: (() -> Void)? = nil) {
    self.init(trip: trip, day: day, host: host, preselect: preselect, controller: nil) { EntitlementsStore.shared.fixMyDay }
    self.onFollowed = onFollowed
  }

  /// Previews: a controller in a set phase, and the switch on.
  init(
    trip: Loci_Trip_TripDraft,
    day: Loci_Trip_TripDay,
    host: FixDayHost,
    preselect: FixPreselect? = nil,
    controller: FixDayController?,
    switchOn: @escaping () -> Bool
  ) {
    self.trip = trip
    self.day = day
    self.host = host
    self.preselect = preselect
    self.controller = controller
    self.switchOn = switchOn
  }

  var body: some View {
    // A new trip or day starts fresh: no result row or Undo from the old one.
    FixDayChipsContent(
      trip: trip, day: day, host: host, preselect: preselect, onFollowed: onFollowed, controller: controller ?? FixDayController(), switchOn: switchOn
    )
    .id("\(trip.id)|\(day.id)")
  }
}

private struct FixDayChipsContent: View {
  let trip: Loci_Trip_TripDraft
  let day: Loci_Trip_TripDay
  let host: FixDayHost
  let preselect: FixPreselect?
  let onFollowed: (() -> Void)?
  let switchOn: () -> Bool
  @State private var controller: FixDayController
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  init(
    trip: Loci_Trip_TripDraft,
    day: Loci_Trip_TripDay,
    host: FixDayHost,
    preselect: FixPreselect?,
    onFollowed: (() -> Void)?,
    controller: @autoclosure () -> FixDayController,
    switchOn: @escaping () -> Bool
  ) {
    self.trip = trip
    self.day = day
    self.host = host
    self.preselect = preselect
    self.onFollowed = onFollowed
    self.switchOn = switchOn
    _controller = State(wrappedValue: controller())
  }

  private static let reasons: [(reason: Loci_Trip_FixReason, title: String)] = [
    (.runningLate, TripEditCopy.fixRunningLate),
    (.raining, TripEditCopy.fixRaining),
    (.closed, TripEditCopy.fixClosed),
    (.cutOne, TripEditCopy.fixCutOne),
  ]

  /// What re-runs the link task: a role appearing, or a new link.
  private struct LinkKey: Equatable {
    let role: FixDayRole?
    let link: FixPreselect?
  }

  private var role: FixDayRole? { FixDayGate.role(trip: trip, day: day, switchOn: switchOn()) }
  /// The trip's own copy of the day, so the picker and the chips see what is open now.
  private var currentDay: Loci_Trip_TripDay { trip.days.first { $0.id == day.id } ?? day }
  private var openStops: [Loci_Trip_TripStop] { FixDayGate.openStops(currentDay) }

  var body: some View {
    let role = role
    if role != nil || controller.phase == .unavailable {
      VStack(alignment: .leading, spacing: 8) {
        if let role {
          Text(role == .coPlanner ? TripEditCopy.suggestFix : TripEditCopy.fixSection)
            .lociCoordStyle(10)
            .accessibilityAddTraits(.isHeader)
          chips
          if FixDayController.showsOfflineNote(isOffline: host.isOffline(), phase: controller.phase) {
            Text(TripEditCopy.fixOffline).font(.lociCaption(13)).foregroundStyle(Color.lociMutedInk)
          }
        }
        status
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .animation(reduceMotion ? nil : .snappy, value: controller.phase)
      .sheet(isPresented: picking) { picker }
      .onChange(of: openStops.isEmpty) { _, empty in
        // The picker never shows an empty list.
        if empty { controller.cancelPicking() }
      }
      .onChange(of: switchOn()) { _, on in controller.noteSwitch(on) }
      .task(id: LinkKey(role: role, link: preselect)) {
        // The controller applies each new link once, whenever it arrives.
        if controller.follow(preselect, host: host) { onFollowed?() }
      }
    }
  }

  private var chips: some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: 8) { ForEach(Self.reasons, id: \.title) { chip($0.reason, $0.title) } }
      Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 8) {
        GridRow { ForEach(Self.reasons.prefix(2), id: \.title) { chip($0.reason, $0.title) } }
        GridRow { ForEach(Self.reasons.suffix(2), id: \.title) { chip($0.reason, $0.title) } }
      }
    }
    .disabled(host.isOffline() || controller.isWorking)
  }

  private func chip(_ reason: Loci_Trip_FixReason, _ title: String) -> some View {
    let chosen = controller.preselected == reason
    return Button(title) { Task { await controller.tap(reason, host: host) } }
      .buttonStyle(MusePillButtonStyle())
      .disabled(!FixDayGate.offers(reason, day: currentDay))
      .overlay { if chosen { Capsule().strokeBorder(Color.lociPrimary, lineWidth: 2).padding(.vertical, 2) } }
      .accessibilityAddTraits(chosen ? .isSelected : [])
  }

  @ViewBuilder private var status: some View {
    switch controller.phase {
    case .idle, .picking:
      EmptyView()
    case .working:
      HStack(spacing: 8) {
        ProgressView()
        Text(TripEditCopy.fixWorking).font(.lociCaption(13)).foregroundStyle(Color.lociMutedInk)
      }
      .accessibilityElement(children: .combine)
    case .done(let model):
      FixResultRow(model: model, undo: .shared) { controller.dismiss() }
    case .said(let text):
      Text(verbatim: text).font(.lociCaption(13)).foregroundStyle(Color.lociInk)
    case .unavailable:
      Text(TripEditCopy.fixUnavailable).font(.lociCaption(13)).foregroundStyle(Color.lociMutedInk)
    }
  }

  private var picking: Binding<Bool> {
    Binding {
      if case .picking = controller.phase { return true }
      return false
    } set: { shown in
      // "Fix it" has already moved the phase on; only a swipe-down cancels.
      if !shown { controller.cancelPicking() }
    }
  }

  private var picker: some View {
    let open = openStops
    var shown: String?
    if case .picking(let selected) = controller.phase {
      shown = open.contains { $0.id == selected } ? selected : open.first?.id
    }
    return NavigationStack {
      List(open, id: \.id) { stop in
        Button {
          controller.select(stopID: stop.id)
        } label: {
          HStack {
            Text(verbatim: stop.name).foregroundStyle(Color.lociInk)
            Spacer()
            if stop.id == shown { Image(systemName: "checkmark").foregroundStyle(Color.lociPrimary) }
          }
          .contentShape(.rect)
        }
        .accessibilityAddTraits(stop.id == shown ? .isSelected : [])
      }
      .navigationTitle(TripEditCopy.closedPickerTitle)
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel", role: .cancel) { controller.cancelPicking() }
        }
        ToolbarItem(placement: .confirmationAction) {
          Button(TripEditCopy.closedPickerConfirm) { Task { await controller.confirmClosed(host: host) } }
            .disabled(shown == nil)
        }
      }
    }
    .presentationDetents([.medium, .large])
  }
}

/// What a fix did: the server's summary and why lines, verbatim, with Undo.
private struct FixResultRow: View {
  let model: TripEditModel
  let undo: TripEditUndo
  let onDismiss: () -> Void

  var body: some View {
    let status = undo.status(model.key)
    VStack(alignment: .leading, spacing: 6) {
      HStack(alignment: .firstTextBaseline) {
        Text(verbatim: model.summary).font(.lociBody(15)).foregroundStyle(Color.lociInk)
        Spacer(minLength: 8)
        Button(action: onDismiss) {
          Image(systemName: "xmark").font(.lociCaption(13).weight(.semibold)).foregroundStyle(Color.lociMutedInk)
            .frame(minWidth: LociTheme.minTapTarget, minHeight: LociTheme.minTapTarget)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(TripEditCopy.dismiss)
      }
      ForEach(model.fixLines) { line in
        VStack(alignment: .leading, spacing: 2) {
          Text(verbatim: line.why).font(.lociCaption(13)).foregroundStyle(Color.lociInk)
          if line.hoursUnverified {
            Text(TripEditCopy.hoursNotVerified)
              .font(.lociCaption(11).weight(.semibold)).foregroundStyle(Color.lociMutedInk)
              .padding(.horizontal, 8).padding(.vertical, 2)
              .background(Color.lociMuted, in: Capsule())
          }
        }
      }
      switch status {
      case .undone:
        Text(TripEditCopy.toastUndone).font(.lociCaption(13)).foregroundStyle(Color.lociMutedInk)
      case .stale:
        Text(TripEditCopy.fixUndoStale).font(.lociCaption(13)).foregroundStyle(Color.lociMutedInk)
      case .undoing:
        Text(TripEditCopy.undoing).font(.lociCaption(13)).foregroundStyle(Color.lociMutedInk)
      case .idle, .failed:
        if model.canUndo {
          Button(TripEditCopy.undo) { Task { await undo.undo(model) } }.buttonStyle(MusePillButtonStyle())
        }
      }
    }
    .sensoryFeedback(trigger: status) { _, new in
      switch new {
      case .undone: .success
      case .stale, .failed: .warning
      case .idle, .undoing: nil
      }
    }
  }
}

#if DEBUG
  private enum FixDayChipsPreview {
    static func trip(_ role: Loci_Trip_TripRole = .owner) -> Loci_Trip_TripDraft {
      var day = Loci_Trip_TripDay()
      day.id = "d1"
      day.dayNumber = 2
      day.date = .init(date: DayTimeline.utcMidnight(ofDayContaining: Date()) ?? Date())
      day.stops = ["Time Out Market", "LX Factory", "Belém Tower"].enumerated().map { index, name in
        var stop = Loci_Trip_TripStop()
        stop.id = "s\(index)"
        stop.name = name
        stop.orderIndex = Int32(index)
        stop.status = index == 0 ? .done : .open
        return stop
      }
      var trip = Loci_Trip_TripDraft()
      trip.id = "t1"
      trip.version = 4
      trip.viewerRole = role
      if role != .owner { trip.owner = .init() }
      trip.days = [day]
      return trip
    }

    static func host(_ trip: Loci_Trip_TripDraft, offline: Bool = false) -> FixDayHost {
      FixDayHost(
        tripID: trip.id,
        dayID: "d1",
        trip: { trip },
        isOffline: { offline },
        recentReading: { nil },
        flush: {},
        adopt: { _, _ in }
      )
    }

    static var applied: TripEditModel {
      var skip = Loci_Trip_FixChange()
      skip.kind = .skipped
      skip.stopID = "s1"
      skip.why = "Skipped LX Factory: you're 40 minutes behind."
      var swap = Loci_Trip_FixChange()
      swap.kind = .replaced
      swap.stopID = "s2"
      swap.newStopID = "s3"
      swap.why = "Belém Tower is closed today; MAAT is a short walk away."
      swap.hoursUnverified = true
      var response = Loci_Trip_FixDayResponse()
      response.trip = trip()
      response.changes = [skip, swap]
      response.summary = "Back on time: one skip, one swap."
      response.priorVersion = 4
      response.appliedVersion = 5
      return TripEditModel(fix: response, tripID: "t1", dayID: "d1", key: "fix:preview")
    }

    static func chips(_ phase: FixDayController.Phase, role: Loci_Trip_TripRole = .owner, offline: Bool = false) -> some View {
      let trip = trip(role)
      let controller = FixDayController()
      controller.previewPhase(phase, preselected: phase == .idle ? .raining : nil)
      return FixDayChips(trip: trip, day: trip.days[0], host: host(trip, offline: offline), controller: controller) { true }
        .padding(LociTheme.defaultPadding)
        .lociCard()
    }
  }

  #Preview("Fix my day — chips") {
    ScrollView {
      VStack(spacing: 16) {
        FixDayChipsPreview.chips(.idle)
        FixDayChipsPreview.chips(.idle, role: .coPlanner)
        FixDayChipsPreview.chips(.idle, offline: true)
      }
      .padding()
    }
    .background(Color.lociPaper)
  }

  #Preview("Fix my day — states") {
    ScrollView {
      VStack(spacing: 16) {
        FixDayChipsPreview.chips(.working(.runningLate))
        FixDayChipsPreview.chips(.done(FixDayChipsPreview.applied))
        FixDayChipsPreview.chips(.said(TripEditCopy.fixNotToday))
        FixDayChipsPreview.chips(.unavailable)
      }
      .padding()
    }
    .background(Color.lociPaper)
  }

  #Preview("Fix my day — picker") {
    FixDayChipsPreview.chips(.picking(selected: "s1"))
  }
#endif
