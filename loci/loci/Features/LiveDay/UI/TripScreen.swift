import LociConnectProto
import SwiftUI

/// Everything the trip screen reaches outside itself for. A value, so design
/// previews hand in a trip, a server and a phone of their own.
nonisolated struct LiveDayEnvironment: Sendable {
  typealias Trip = Loci_Trip_TripDraft

  /// GetTrip. Its errors are `APIError`s, so the cache can tell "offline"
  /// from a server that refused.
  var loadTrip: @Sendable (_ id: String) async throws -> Trip
  var client = TripEditClient.live
  var marks = StopMarkClient.live
  var cache = RouteLegCache.shared
  var preferences = OriginStore()
  var outbox = StopMarkOutbox()
  var location = LiveDayLocationClient.live
  /// Reads and writes the phone's copy of the trip (`LocalCache`, kind
  /// `.trip`): the copy Overview draws from, so the two agree offline.
  var usesCache = true
  /// The phone has no network. Design previews only: the app learns it from
  /// the cache and from a tick that could not be sent.
  var isOffline = false
  /// The trip Overview shows without the network. Design previews only.
  var overviewTrip: Trip?

  static let live = LiveDayEnvironment(
    loadTrip: { id in
      var request = Loci_Trip_GetTripRequest()
      request.tripID = id
      return try await rpc("Could not load the trip.", request) { await TripAPI.client.getTrip(request: $0, headers: [:]) }
    }
  )
}

/// A trip: its day on the map, or its Overview.
///
/// Overview is `TripEditorView`, unchanged. Day is the live day. Takes what
/// the callers of `TripEditorView(tripID:swapStopID:)` pass, so swapping one
/// for the other is a one-line change at each entry point.
struct TripScreen: View {
  enum Tab: Hashable {
    case day
    case overview
  }

  let tripID: String

  @State private var tab: Tab?
  @State private var store: LiveDayStore?
  @State private var swapStopID: String?
  private let environment: LiveDayEnvironment
  private let initial: LiveDayView.Initial

  init(
    tripID: String,
    swapStopID: String? = nil,
    environment: LiveDayEnvironment = .live,
    initial: LiveDayView.Initial = LiveDayView.Initial()
  ) {
    self.tripID = tripID
    self.environment = environment
    self.initial = initial
    _swapStopID = State(initialValue: swapStopID)
    // A brief's "swap this stop" opens the picker, which lives in Overview.
    _tab = State(initialValue: swapStopID == nil ? nil : .overview)
  }

  var body: some View {
    Group {
      switch tab {
      case .overview:
        overview
      case .day:
        if let store {
          LiveDayView(store: store, location: environment.location, initial: initial) { show(.overview) }
        } else {
          loading
        }
      case nil:
        loading
      }
    }
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      ToolbarItem(placement: .principal) {
        Picker("Show", selection: Binding(get: { tab ?? .day }, set: { show($0) })) {
          Text("Day").tag(Tab.day)
          Text("Overview").tag(Tab.overview)
        }
        .pickerStyle(.segmented)
        .fixedSize()
        .disabled(store == nil)
      }
    }
    .task { await load() }
    // A card confirmed in Ask Loci changed the trip under this screen.
    .onChange(of: AskLociController.shared.changes) { Task { await store?.reload() } }
  }

  @ViewBuilder private var overview: some View {
    if let trip = environment.overviewTrip {
      TripEditorView(tripID: tripID, trip: store?.trip ?? trip, checklist: .preview(tripID: tripID), isOffline: true)
    } else {
      TripEditorView(tripID: tripID, swapStopID: swapStopID)
    }
  }

  private var loading: some View {
    ProgressView("Loading the day…")
      .font(.lociCaption(13)).tint(Color.lociMutedInk)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(Color.lociPaper.ignoresSafeArea())
  }

  // MARK: Loading

  private func load() async {
    guard store == nil else { return }
    guard environment.usesCache else {
      if let trip = try? await environment.loadTrip(tripID) { adopt(trip) } else { tab = tab ?? .overview }
      store?.setOffline(environment.isOffline)
      return
    }
    let loaded = await cacheThrough(Loci_Trip_TripDraft.self, kind: .trip, id: tripID, onCached: { adopt($0.value) }) {
      try await environment.loadTrip(tripID)
    }
    guard let trip = loaded.value else {
      // Nothing to draw a day from. Overview says what went wrong.
      tab = tab ?? .overview
      return
    }
    adopt(trip)
    // A copy the server did not confirm: ticks are kept, reordering waits.
    store?.setOffline(loaded.staleSince != nil)
  }

  /// The phone's copy first, then the server's on top of it.
  private func adopt(_ trip: Loci_Trip_TripDraft) {
    if let store {
      store.queue.adopt(trip)
      return
    }
    let opening = LiveDayFormat.opening(for: trip)
    // A trip that opens on Overview still has a Day to switch to, if it has days.
    let forced = trip.days.first { $0.id == initial.dayID }?.id
    let dayID: String?
    switch opening {
    case _ where forced != nil: dayID = forced
    case .day(let id): dayID = id
    case .overview: dayID = trip.days.min { $0.dayNumber < $1.dayNumber }?.id
    }
    if let dayID {
      store = LiveDayStore(
        trip: trip,
        dayID: dayID,
        client: environment.client,
        marks: environment.marks,
        cache: environment.cache,
        preferences: environment.preferences,
        outbox: environment.outbox
      )
    }
    if tab == nil { tab = (opening == .overview && forced == nil) || store == nil ? .overview : .day }
  }

  // MARK: Day and Overview

  /// Each side holds its own copy of the trip. Going to Overview, the order
  /// still waiting is saved first; coming back, the day is read again.
  private func show(_ next: Tab) {
    guard next != tab else { return }
    Task {
      if next == .overview { await store?.leave() }
      // The swap picker opens once; coming back to Overview must not reopen it.
      if tab == .overview { swapStopID = nil }
      tab = next
      guard next == .day, let store else { return }
      await store.reload()
      guard store.model == nil else { return }
      // The day shown was removed in Overview.
      if case .day(let id) = LiveDayFormat.opening(for: store.trip) {
        store.select(dayID: id)
      } else if let first = store.trip.days.min(by: { $0.dayNumber < $1.dayNumber }) {
        store.select(dayID: first.id)
      } else {
        tab = .overview
      }
    }
  }
}
