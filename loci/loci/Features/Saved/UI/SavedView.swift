import LociConnectProto
import SwiftProtobuf
import SwiftUI

/// Saved (web: /saved; /favorites and /bookmarks redirect here). Places from
/// FavoritesService.GetFavorites, itineraries from ItineraryService.GetUserItineraries,
/// lists from ListService (`ListsRows`, the same rows as Profile › Lists).
struct SavedView: View {
  enum Segment: String, CaseIterable {
    case places = "Places", itineraries = "Itineraries", lists = "Lists"

    var title: LocalizedStringKey {
      switch self {
      case .places: "Places"
      case .itineraries: "Itineraries"
      case .lists: "Lists"
      }
    }
  }

  @State private var segment = Segment.places
  @State private var favorites: [Loci_Favorites_V1_FavoriteItem] = []
  @State private var itineraries: [Loci_Itinerary_UserSavedItinerary] = []
  @State private var loadedFavorites: Loaded<Loci_Favorites_V1_GetFavoritesResponse>?
  @State private var isLoading = true
  @State private var error: String?
  @State private var linked: AppLink?
  @State private var lists = ListsStore()
  /// Own kept trips and the trips that stand in for bookmarks (new servers only).
  @State private var savedTrips = SavedTripsModel(client: .live, tracking: .shared)
  /// The row actions of a kept trip: the same store My trips uses.
  @State private var tripActions = TripsListStore(client: .live, tracking: .shared, toasts: .shared)
  @State private var renaming: Loci_Trip_TripDraft?
  private let router = AppRouter.shared

  var body: some View {
    NavigationStack {
      List {
        Picker("Saved", selection: $segment) { ForEach(Segment.allCases, id: \.self) { Text($0.title) } }
          .pickerStyle(.segmented).listRowBackground(Color.clear).listRowInsets(EdgeInsets())

        switch segment {
        case .places:
          ForEach(favorites, id: \.id) { item in
            NavigationLink(value: item) {
              HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: SavedPlace.kindSymbol(item.contentType))
                  .foregroundStyle(Color.lociForest)
                  .frame(width: 20)
                  .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                  Text(item.itemName).font(.lociHeadline(16)).foregroundStyle(Color.lociInk)
                  HStack {
                    Text(SavedPlace.kindLabel(item.contentType))
                    if !item.cityName.isEmpty { Text(item.cityName) }
                    if !item.category.isEmpty { Text(item.category) }
                    if item.rating > 0 { Text("★ \(item.rating, format: .number.precision(.fractionLength(1)))") }
                  }
                  .lociCoordStyle(10)
                  if !item.notes.isEmpty { Text(item.notes).font(.lociCaption()).foregroundStyle(Color.lociMutedInk).lineLimit(2) }
                }
              }
            }
            .listRowBackground(Color.lociCard)
            .swipeActions { Button("Remove", role: .destructive) { Task { await remove(item) } } }
          }
        case .itineraries:
          itinerarySections
        case .lists:
          ListsRows(store: lists)
        }
      }
      .listStyle(.insetGrouped)
      .scrollContentBackground(.hidden)
      .background(Color.lociPaper.ignoresSafeArea())
      .overlay {
        if !isLoading, segment == .places, favorites.isEmpty {
          LociEmptyState(title: "No saved places", message: "Save a place from any result and it lands here.")
        } else if !isLoading, segment == .itineraries, savedTrips.failure == nil, savedTrips.keptTrips.isEmpty,
          savedTrips.older(itineraries).isEmpty
        {
          LociEmptyState(title: "No saved itineraries", message: "Save an itinerary from its page.")
        }
      }
      .navigationTitle("Saved")
      .appRouteDestinations()
      .navigationDestination(for: Loci_Itinerary_UserSavedItinerary.self) { SavedItineraryView(itinerary: $0) }
      .navigationDestination(for: Loci_Favorites_V1_FavoriteItem.self) { item in
        // Unsaving from the detail takes the row out here too; saving it
        // again puts it back where it was.
        SavedPlaceDetailView(item: item) { isSaved in
          if isSaved {
            if !favorites.contains(where: { $0.id == item.id }) { Task { await load() } }
          } else {
            favorites.removeAll { $0.id == item.id }
          }
        }
      }
      .navigationDestination(item: $linked) { AppLinkDestination(link: $0) }
      .listsChrome(store: lists, isActive: segment == .lists)
      .refreshable { await refresh() }
      .errorAlert($error)
      // Failures and conflicts from a kept trip's row actions.
      .errorAlert(Binding(get: { tripActions.error }, set: { if $0 == nil { tripActions.clearError() } }))
      .alert(
        "Trip changed",
        isPresented: Binding(get: { tripActions.notice != nil }, set: { if !$0 { tripActions.clearNotice() } })
      ) {
        Button("OK") { tripActions.clearNotice() }
      } message: {
        Text(tripActions.notice ?? "")
      }
      .task(id: savedTrips.loadKey) { await load() }
      // A trip mutation, here (a kept trip's row action) or on another page (the
      // editor's delete, Undo, history restore): the only trigger that reloads.
      .onChange(of: TripListChanges.shared.count) { Task { await load() } }
      .sheet(item: $renaming) { trip in
        RenameTripSheet(trip: trip) { title in Task { await tripActions.rename(trip, to: title) } }
      }
      // A card confirmed in Ask Loci, over this page.
      .onChange(of: AskLociController.shared.changes) { Task { await refresh() } }
      .onAppear(perform: openPending)
      .onChange(of: router.pendingLink) { openPending() }
    }
  }

  @ViewBuilder private var itinerarySections: some View {
    if savedTrips.showsTrips {
      tripSections
    } else {
      // An old or unknown server: the bare bookmark list, as before trip tracking.
      ForEach(itineraries, id: \.id) { itinerary in itineraryRow(itinerary) }
    }
  }

  @ViewBuilder private var tripSections: some View {
    let older = savedTrips.older(itineraries)
    if !savedTrips.keptTrips.isEmpty {
      Section {
        ForEach(savedTrips.keptTrips, id: \.id) { trip in
          NavigationLink(value: AppRoute.trip(id: trip.id)) { TripRowLabel(trip: trip) }
            .listRowBackground(Color.lociCard)
            .tripRowActions(for: trip, store: tripActions, renaming: $renaming)
        }
      }
    }
    if !older.isEmpty {
      Section {
        ForEach(older, id: \.id) { itinerary in itineraryRow(itinerary) }
      } header: {
        if !savedTrips.keptTrips.isEmpty { Text("Older saves") }
      }
    }
  }

  private func itineraryRow(_ itinerary: Loci_Itinerary_UserSavedItinerary) -> some View {
    NavigationLink(value: itinerary) {
      VStack(alignment: .leading, spacing: 3) {
        Text(itinerary.title).font(.lociHeadline(16)).foregroundStyle(Color.lociInk)
        HStack {
          if itinerary.hasEstimatedDurationDays { Text("^[\(Int(itinerary.estimatedDurationDays)) day](inflect: true)") }
          if itinerary.hasCreatedAt { Text(itinerary.createdAt.date, style: .date) }
        }
        .lociCoordStyle(10)
      }
    }
    .listRowBackground(Color.lociCard)
    .swipeActions { Button("Delete", role: .destructive) { Task { await delete(itinerary) } } }
  }

  /// A `/lists/:id` link: the Lists segment, with the list pushed on top.
  private func openPending() {
    guard let link = router.takeLink(for: .saved) else { return }
    segment = .lists
    linked = link
  }

  private func refresh() async { if segment == .lists { await lists.load() } else { await load() } }

  /// The phone's copies first, then the server; offline keeps them and says so.
  private func load() async {
    isLoading = favorites.isEmpty && itineraries.isEmpty
    async let places = loadFavorites()
    async let saved = loadItineraries()
    async let trips: Void = savedTrips.load()
    let (loadedPlaces, loadedSaved, _) = await (places, saved, trips)
    // The probe flipping the support restarts this task; a cancelled fetch
    // with no copy comes back missing, which is no error to show.
    guard !Task.isCancelled else { return }
    loadedFavorites = loadedPlaces
    if let value = loadedPlaces.value { favorites = value.favorites }
    if let value = loadedSaved.value { itineraries = value.itineraries }
    if case .missing(let reason) = loadedPlaces, case .missing = loadedSaved {
      error = reason.userMessage
    } else if let failure = savedTrips.failure {
      // Kept trips did not load and the phone has no copy: never "No saved itineraries".
      error = failure
    }
    isLoading = false
  }

  /// web: lib/api/favorites.ts — userId is required non-empty by validation and ignored by the server.
  private func loadFavorites() async -> Loaded<Loci_Favorites_V1_GetFavoritesResponse> {
    var request = Loci_Favorites_V1_GetFavoritesRequest()
    request.userID = AuthSessionManager.shared.currentUserID ?? "me"
    request.limit = 1000
    let sent = request
    return await cacheThrough(
      Loci_Favorites_V1_GetFavoritesResponse.self, kind: .saved, id: "favorites", onCached: { favorites = $0.value.favorites }
    ) {
      try await rpc("Could not load saved places.", sent) { await SavedAPI.favorites.getFavorites(request: $0, headers: [:]) }
    }
  }

  /// web: lib/api/itineraries.ts — page_size is capped at 100 by validation.
  private func loadItineraries() async -> Loaded<Loci_Itinerary_GetUserItinerariesResponse> {
    var request = Loci_Itinerary_GetUserItinerariesRequest()
    request.pagination.page = 1
    request.pagination.pageSize = 100
    let sent = request
    return await cacheThrough(
      Loci_Itinerary_GetUserItinerariesResponse.self, kind: .saved, id: "itineraries", onCached: { itineraries = $0.value.itineraries }
    ) {
      try await rpc("Could not load saved itineraries.", sent) { await SavedAPI.itineraries.getUserItineraries(request: $0, headers: [:]) }
    }
  }

  private func remove(_ item: Loci_Favorites_V1_FavoriteItem) async {
    var request = Loci_Favorites_V1_RemoveFromFavoritesRequest()
    request.userID = AuthSessionManager.shared.currentUserID ?? "me"
    request.itemID = item.itemID
    request.contentType = item.contentType
    do {
      _ = try await rpc("Could not remove it.", request) { await SavedAPI.favorites.removeFromFavorites(request: $0, headers: [:]) }
      favorites.removeAll { $0.id == item.id }
    } catch { self.error = error.userMessage }
  }

  private func delete(_ itinerary: Loci_Itinerary_UserSavedItinerary) async {
    var request = Loci_Itinerary_DeleteBookmarkRequest()
    request.itineraryID = itinerary.id
    do {
      _ = try await rpc("Could not delete it.", request) { await SavedAPI.itineraries.deleteBookmark(request: $0, headers: [:]) }
      itineraries.removeAll { $0.id == itinerary.id }
    } catch { self.error = error.userMessage }
  }
}

/// An older save. The server turns it into a trip the first time it is opened,
/// and the trip shows in its place, so its stops can be ticked. With no trip to
/// show, the save itself opens.
struct SavedItineraryView: View {
  let itinerary: Loci_Itinerary_UserSavedItinerary
  /// False for one somebody shared: only the owner's save becomes a trip.
  var isOwn = true

  enum Phase: Equatable { case asking, trip(String), save }

  @State private var phase = Phase.asking

  var body: some View {
    Group {
      switch phase {
      case .asking:
        if isOwn {
          ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.lociPaper.ignoresSafeArea())
        } else {
          OlderSaveView(itinerary: itinerary)
        }
      case .trip(let id): TripScreen(tripID: id)
      case .save: OlderSaveView(itinerary: itinerary)
      }
    }
    .task(id: itinerary.id) {
      guard isOwn, phase == .asking else { return }
      let tripID = await OlderSave.tripID(for: itinerary.id)
      guard !Task.isCancelled else { return }
      if let tripID {
        phase = .trip(tripID)
        TripListChanges.shared.bump()
      } else {
        phase = .save
      }
    }
  }
}

/// A saved itinerary with no trip: its markdown, and a way back to the session that made it.
private struct OlderSaveView: View {
  let itinerary: Loci_Itinerary_UserSavedItinerary
  /// Walk it: the itinerary's days, loaded from the search that made it.
  @State private var days: [WalkDay] = []
  @State private var walking: WalkDay?
  @State private var picking = false
  @State private var loading = false
  @State private var error: String?
  @State private var share: ShareSheetItem?

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 12) {
        Text(itinerary.title).font(.lociDisplay(28))
        if itinerary.hasDescription_p, !itinerary.description_p.isEmpty { Text(itinerary.description_p).font(.lociBody()) }
        if !itinerary.markdownContent.isEmpty {
          Text((try? AttributedString(markdown: itinerary.markdownContent, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(itinerary.markdownContent))
            .font(.lociBody())
        }
        if itinerary.hasSessionID, !itinerary.sessionID.isEmpty {
          Button {
            Task { await loadDays() }
          } label: {
            Label(loading ? "Loading stops…" : "Walk it", systemImage: "figure.walk")
          }
          .buttonStyle(.borderedProminent).tint(.lociForest)
          .disabled(loading)
          NavigationLink(
            "Open the search that made it",
            value: SessionLink(destination: .itinerary, sessionId: itinerary.sessionID, domain: "itinerary")
          )
        }
      }
      .padding(LociTheme.defaultPadding)
    }
    .background(Color.lociPaper.ignoresSafeArea())
    .navigationBarTitleDisplayMode(.inline)
    .toolbar { ShareLink(item: shareText) }
    .task(id: itinerary.id) {
      let item = ShareSheetItem(target: .itinerary(id: itinerary.id, title: itinerary.title))
      share = item
      await item.prepare()
    }
    .navigationDestination(item: $walking) { WalkDayView(day: $0) }
    .confirmationDialog("Which day?", isPresented: $picking, titleVisibility: .visible) {
      ForEach(days) { day in Button(day.title) { walking = day } }
    }
    .errorAlert($error)
  }

  /// The stops live in the search result, not the saved itinerary: restore it,
  /// then walk its only day or ask which one.

  /// The link once minted; until then the markdown (or the title) as before.
  private var shareText: String {
    if let share, share.url != nil { return share.text }
    return itinerary.markdownContent.isEmpty ? itinerary.title : itinerary.markdownContent
  }

  private func loadDays() async {
    loading = true
    defer { loading = false }
    let link = SessionLink(destination: .itinerary, sessionId: itinerary.sessionID, domain: "itinerary")
    guard let state = await SearchSessionController.shared.state(for: link) else {
      error = "Couldn't load the stops for this itinerary"
      return
    }
    days = WalkDay.days(from: state)
    switch days.count {
    case 0: error = "Couldn't load the stops for this itinerary"
    case 1: walking = days[0]
    default: picking = true
    }
  }
}

nonisolated enum SavedAPI {
  static let favorites = Loci_Favorites_V1_FavoritesServiceClient(client: ConnectTransport.shared.protocolClient)
  static let itineraries = Loci_Itinerary_ItineraryServiceClient(client: ConnectTransport.shared.protocolClient)
}
