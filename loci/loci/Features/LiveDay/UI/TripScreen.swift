import CoreLocation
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
  var ledger = StopVisitLedger()
  /// SuggestStopOrder, for Best order.
  var orders = StopOrderClient.live
  /// Whether the server has locks and Best order. Nil is the app's own.
  var capability: StopOrderCapability?
  /// The trip's searches, for the other places they found.
  var places = DayPlacesLoader.live
  /// The account signed in: whose ticks these are.
  var accountID: @MainActor @Sendable () -> String = { AuthSessionManager.shared.currentUserID ?? "" }
  var location = LiveDayLocationClient.live
  /// The phone's copy of the trip (kind `.trip`): the one Overview draws from,
  /// so the two agree offline. Nil in previews, which keep nothing.
  var tripCache: LocalCache? = .shared
  /// How many suggestions wait on a trip. Nil when nobody could say.
  var suggestions: @Sendable (_ tripID: String) async -> Int? = { _ in nil }
  /// Tells My trips and Saved about a trip the server returned, as Overview
  /// does: any edit keeps a draft, which moves it between lists.
  var syncLists: @MainActor @Sendable (_ old: Trip, _ new: Trip) async -> Void = { _, _ in }
  /// The phone has no network. Design previews only: the app learns it from
  /// the cache and from a tick that could not be sent.
  var isOffline = false
  /// The trip Overview shows without the network. Design previews only.
  var overviewTrip: Trip?
  /// Whether the server offers trip progress (the one switch: Entitlements.tripProgress).
  var tripProgress: @MainActor @Sendable () -> Bool = { EntitlementsStore.shared.tripProgress }
  /// GetTripProgress, MarkSeenStops and the finish heal.
  var progress = TripProgressClient.live
  /// Where the phone is, for the city and the order Pick up opens with.
  var leftoverFix: @Sendable () async -> CLLocationCoordinate2D? = { try? await CurrentLocation.fetch() }
  /// My trips and Saved read again, once, after a visit that ticked stops.
  var refreshLists: @MainActor @Sendable () async -> Void = {
    await TripListCache.refreshAll(using: .live, cache: .shared)
    TripListChanges.shared.bump()
  }

  static let live = LiveDayEnvironment(
    loadTrip: { id in
      var request = Loci_Trip_GetTripRequest()
      request.tripID = id
      return try await rpc("Could not load the trip.", request) { await TripAPI.client.getTrip(request: $0, headers: [:]) }
    },
    suggestions: { id in try? await TripProposalsAPI.list(tripID: id).count },
    syncLists: liveDaySync { new in TripEditorActions(current: { new }, adopt: { _ in }, reload: {}) }
  )

  /// The live day's own server trips (its ticks, saves and reloads), for `syncLists`: the lists
  /// and the Lock Screen follow them, a walk does not. The walk is bound to this store, and a tick
  /// does not bump the version, so handing a tick's trip back through `adoptEdited` could wind a
  /// later tick back and the two would loop. Edits made elsewhere still reach the walk.
  static func liveDaySync(
    _ editor: @escaping @MainActor @Sendable (Trip) -> TripEditorActions
  ) -> @MainActor @Sendable (_ old: Trip, _ new: Trip) async -> Void {
    { old, new in await editor(new).syncLists(from: old, to: new, rebuildsWalk: false) }
  }
}

/// A trip: its day on the map, or its Overview.
///
/// Day is the live day. Overview is `TripEditorView`, which nothing else
/// opens: every link to a trip comes here. Both take the trip the other last
/// had from the server, so neither sends a version the other has moved past.
struct TripScreen: View {
  @State private var model: TripScreenModel
  private let environment: LiveDayEnvironment
  private let initial: LiveDayView.Initial

  /// `opensOn` is for a link that is about one side: a suggestion or a comment
  /// opens on Overview, which is where they show. `dayID` is for one that
  /// names a day.
  init(
    tripID: String,
    opensOn tab: TripScreenModel.Tab? = nil,
    swapStopID: String? = nil,
    dayID: String? = nil,
    fix: FixPreselect? = nil,
    environment: LiveDayEnvironment = .live,
    initial: LiveDayView.Initial = LiveDayView.Initial()
  ) {
    self.environment = environment
    self.initial = initial
    _model = State(
      initialValue: TripScreenModel(
        tripID: tripID, opensOn: tab, swapStopID: swapStopID, dayID: dayID, fix: fix, environment: environment
      )
    )
  }

  var body: some View {
    Group {
      switch model.tab {
      case .overview:
        overview
      case .day:
        if let store = model.store {
          LiveDayView(store: store, location: environment.location, initial: initial(with: model.fix), onFixFollowed: { model.fixFollowed() }) {
            show(.overview)
          }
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
        TripTabPicker(model: model) { show($0) }
      }
    }
    .task {
      await model.load()
      await model.loadProgress()
    }
    .onDisappear { Task { await model.left() } }
    // Once, for both sides: Overview's Pick up, and a walk that was cut off.
    .navigationDestination(item: $model.leftovers) { route in
      if let store = model.store {
        LeftoversWalkView(
          store: store,
          city: route.city,
          fix: environment.leftoverFix,
          progressOn: environment.tripProgress,
          accountID: environment.accountID,
          returnsOnly: route.returnsOnly,
          refresh: route.readsTrip ? { await model.readTripAgain() } : nil
        )
      }
    }
    // A card confirmed in Ask Loci changed the trip under this screen.
    .onChange(of: AskLociController.shared.changes) { Task { await model.store?.reload() } }
  }

  @ViewBuilder private var overview: some View {
    if let trip = environment.overviewTrip {
      TripEditorView(
        tripID: model.tripID,
        trip: model.store?.trip ?? trip,
        checklist: .preview(tripID: model.tripID),
        isOffline: true,
        live: model.overviewLive
      )
    } else {
      TripEditorView(
        tripID: model.tripID, trip: model.store?.queue.server, swapStopID: model.swapStopID, live: model.overviewLive
      ) { model.adoptFromOverview($0) }
    }
  }

  private var loading: some View {
    ProgressView("Loading the day…")
      .font(.lociCaption(13)).tint(Color.lociMutedInk)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(Color.lociPaper.ignoresSafeArea())
  }

  /// The screen's opening state, with the fix a link chose once the model has decided to keep it.
  private func initial(with fix: FixPreselect?) -> LiveDayView.Initial {
    var opened = initial
    opened.fix = fix
    return opened
  }

  private func show(_ tab: TripScreenModel.Tab) {
    Task { await model.show(tab) }
  }
}

/// The trip's two sides.
struct TripTabPicker: View {
  let model: TripScreenModel
  let onShow: (TripScreenModel.Tab) -> Void

  var body: some View {
    Picker("Show", selection: Binding(get: { model.tab ?? .day }, set: { onShow($0) })) {
      Text("Day").tag(TripScreenModel.Tab.day)
      Text(verbatim: model.overviewTitle).accessibilityLabel(Text(verbatim: model.overviewSpoken)).tag(TripScreenModel.Tab.overview)
    }
    .pickerStyle(.segmented)
    .fixedSize()
    .disabled(model.store == nil)
  }
}
