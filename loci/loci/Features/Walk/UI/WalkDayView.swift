import CoreLocation
import LociConnectProto
import MapKit
import SwiftUI

/// Walk a day stop by stop, Near me style: the route to the next stop, the
/// walker, a camera that follows, and a pause at each stop.
struct WalkDayView: View {
  let day: WalkDay
  /// The trip's ticks, for a day the traveller owns: the walk starts at the
  /// next open stop and offers "Done?" on arrival.
  var ticks: WalkTicks?
  private let walk = StopWalk.shared
  @State private var camera: MapCameraPosition = .userLocation(fallback: .automatic)
  @State private var following = true
  @State private var lastStepAt = Date.distantPast
  @State private var showList = false
  @State private var error: String?
  /// `.task` runs again on every appear (tab switches, popping a child); the
  /// walk starts once per push and never again behind the person's back.
  @State private var didBegin = false
  @State private var starting = false
  @Environment(\.dismiss) private var dismiss
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    Map(position: $camera) {
      WalkMapLayer.content(
        navigator: walk.navigator,
        location: walk.location,
        heading: WalkMapLayer.heading(location: walk.location, navigator: walk.navigator),
        isMoving: WalkMapLayer.isMoving(speed: walk.location?.speed, lastStepAt: lastStepAt)
      )
      ForEach(Array(shown.stops.enumerated()), id: \.element.id) { i, stop in
        Marker(stop.name, monogram: Text("\(i + 1)"), coordinate: stop.coordinate).tint(tint(i))
      }
    }
    .mapControls {
      MapUserLocationButton()
      MapCompass()
    }
    .overlay(alignment: .top) {
      if walk.navigator.isNavigating, !following { RecenterButton { follow() } }
    }
    .safeAreaInset(edge: .bottom) {
      WalkDayCard(
        walk: walk,
        withoutLocation: shown.withoutLocation,
        isStarting: starting,
        onStart: { Task { await begin() } },
        onEnd: {
          Task {
            await walk.end()
            dismiss()
          }
        },
        chips: { chips }
      )
      .padding(.bottom, 8)
    }
    .navigationTitle(day.title)
    .askLociContext(AskLociScreen(screen: "walk"))
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      ToolbarItem(placement: .primaryAction) {
        Button("Stops", systemImage: "list.number") { showList = true }.disabled(walk.phase == .idle)
      }
    }
    .sheet(isPresented: $showList) {
      WalkStopList(walk: walk) { i in
        showList = false
        Task {
          await walk.jump(to: i)
          follow()
        }
      }
      .presentationDetents([.medium, .large])
    }
    .errorAlert($error)
    .task {
      guard !didBegin else { return }
      didBegin = true
      await begin()
    }
    .onChange(of: walk.location) { _, location in
      guard walk.navigator.isNavigating, following, let location else { return }
      withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.8)) {
        camera = WalkMapLayer.followCamera(at: location, heading: WalkMapLayer.heading(location: location, navigator: walk.navigator))
      }
    }
    .onChange(of: camera) { _, position in
      if position.positionedByUser, walk.navigator.isNavigating { withAnimation { following = false } }
    }
    .onChange(of: walk.phase) { _, phase in
      if phase == .walking { follow() }
    }
    .sensoryFeedback(.success, trigger: walk.phase) { (_: StopWalk.Phase, phase: StopWalk.Phase) -> Bool in phase == .arrived || phase == .done }
    .onChange(of: walk.tracker.steps) {
      lastStepAt = Date()
      walk.refreshActivity()
    }
  }

  /// The day as the walk has it now: a fix, an AI edit or an Undo rebuilds a running walk's stops.
  private var shown: WalkDay { walk.isWalking(key: day.id) ? walk.day ?? day : day }

  /// Fix my day for a trip walk with ticks; the chips themselves decide whether today is fixable.
  @ViewBuilder private var chips: some View {
    if let fixDay = Self.fixDay(for: day, ticks: ticks), let ticks, let host = ticks.fixHost, let trip = ticks.trip?() {
      FixDayChips(trip: trip, day: fixDay, host: host)
    }
  }

  /// The trip day a walk's chips are for: only a trip walk whose ticks carry a fix host and that
  /// trip and day. No "today" check here: `FixDayGate.role` is the only one.
  static func fixDay(for walk: WalkDay, ticks: WalkTicks?) -> Loci_Trip_TripDay? {
    guard let ticks, ticks.fixHost != nil, let trip = ticks.trip?(), let dayID = walk.tripDayID,
      walk.tripID == trip.id, ticks.tripID == trip.id, ticks.dayID == dayID
    else { return nil }
    return trip.days.first { $0.id == dayID }
  }

  private func tint(_ i: Int) -> Color {
    if walk.visited.contains(i) || walk.skipped.contains(i) { return Color.lociMutedInk.opacity(0.5) }
    if (walk.phase == .walking && i == walk.index) || (walk.phase == .arrived && i == walk.upcoming) { return .lociCoral }
    return LociTheme.dayColor(1)
  }

  /// Reattach to this day's walk if it is already running; otherwise start it.
  private func begin() async {
    if walk.isWalking(key: day.id) { walk.adopt(ticks) }
    guard !walk.isWalking(key: day.id), !starting else { return }
    starting = true
    defer { starting = false }
    do {
      let here = try await CurrentLocation.fetch()
      await walk.start(day, from: here, ticks: ticks)
    } catch CurrentLocation.Failure.denied {
      error = "Allow location in Settings to walk this day"
    } catch {
      self.error = error.userMessage
    }
  }

  private func follow() {
    withAnimation { following = true }
    guard let location = walk.location else {
      camera = .userLocation(followsHeading: true, fallback: .automatic)
      return
    }
    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.8)) {
      camera = WalkMapLayer.followCamera(at: location, heading: WalkMapLayer.heading(location: location, navigator: walk.navigator))
    }
  }
}
