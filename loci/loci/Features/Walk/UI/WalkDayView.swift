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
  /// Set when the walk is over what is left in one city.
  var leftovers: LeftoverWalk?
  /// The way to another city. Nil with trip progress off: the walk can then only be finished or ended.
  var onCity: ((String) -> Void)?
  /// Where the phone was a moment ago: the walk starts from here without asking again.
  var from: CLLocationCoordinate2D?
  var walk = StopWalk.shared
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
      VStack(spacing: 0) {
        if let leftovers, let onCity, leftovers.cities.count >= 2 {
          LeftoverCitySwitcher(cities: leftovers.cities, selectedKey: leftovers.cityKey, onSelect: onCity).padding(.top, 8)
        }
        if walk.navigator.isNavigating, !following { RecenterButton { follow() } }
      }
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
        leftovers: leftoverCard,
        onNext: { onCity?($0.key) },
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
      WalkStopList(walk: walk, note: { leftovers?.isComeBack($0) == true ? TripProgressCopy.skippedLastTime : nil }) { i in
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
      await begin(from: from)
    }
    // Standing still, the phone may send no new fix: a stop seen or taken out elsewhere is followed from here.
    .onChange(of: followed) { Task { await walk.followTicks() } }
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

  /// What the walk is waiting on: the next stop to see, and the shown state of the one walked to or asked about.
  private struct Followed: Equatable {
    var upcoming: Int?
    var stopID: String?
    var status: LiveStopStatus?
  }

  private var followed: Followed {
    let stopID = walk.stops.indices.contains(walk.index) ? walk.stops[walk.index].id : nil
    return Followed(upcoming: walk.upcoming, stopID: stopID, status: stopID.flatMap { walk.ticks?.status($0) })
  }

  private var leftoverCard: LeftoverCard? {
    guard let leftovers, let trip = ticks?.trip?() else { return nil }
    return LeftoverCard(
      walk: leftovers, walkIsOver: walk.phase == .done, trip: trip, now: Date(), timeZone: .current, offersMore: onCity != nil
    )
  }

  /// What is left, on a leftovers walk. Else Fix my day for a trip walk with ticks; the chips
  /// themselves decide whether today is fixable.
  @ViewBuilder private var chips: some View {
    if let leftovers {
      // The last stop's Done shows before the server has answered it.
      if leftovers.leftCount > 0 {
        Text(TripProgressCopy.left(leftovers.leftCount)).lociCoordStyle(10).accessibilityIdentifier("left-count")
      }
    } else if let fixDay = Self.fixDay(for: day, ticks: ticks), let ticks, let host = ticks.fixHost, let trip = ticks.trip?() {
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

  /// Reattach to this day's walk if it is already running; otherwise start it, from `known` or
  /// from where the phone says it is.
  private func begin(from known: CLLocationCoordinate2D? = nil) async {
    if walk.isWalking(key: day.id) {
      walk.adopt(ticks)
      // What was seen elsewhere while no screen was up.
      await walk.followTicks()
    }
    guard !walk.isWalking(key: day.id), !starting else { return }
    starting = true
    defer { starting = false }
    do {
      let here = if let known { known } else { try await CurrentLocation.fetch() }
      guard Self.mayStart(day, leftovers: leftovers) else { return }
      await walk.start(day, from: here, ticks: ticks)
    } catch CurrentLocation.Failure.denied {
      error = "Allow location in Settings to walk this day"
    } catch {
      self.error = error.userMessage
    }
  }

  /// A position may come late: by then the leftovers walk may have gone on to another city, whose
  /// screen is up and whose walk this would end.
  static func mayStart(_ day: WalkDay, leftovers: LeftoverWalk?) -> Bool {
    leftovers.map { $0.cityKey == day.leftCityKey } ?? true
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
