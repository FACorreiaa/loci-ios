import LociConnectProto
import SwiftProtobuf
import SwiftUI

/// Trips (web: /trips). TripService.ListTrips; rows open the editor (/trips/:id).
/// With trip tracking on the server it adds Kept, Drafts and Recently deleted
/// chips and row actions; otherwise it is the plain list.
public struct TripsView: View {
  @State private var store = TripsListStore(client: .live, tracking: .shared, toasts: .shared)
  @State private var renaming: Loci_Trip_TripDraft?

  public init() {}

  public var body: some View {
    @Bindable var store = store
    List {
      if store.showsChips {
        Section {
          Picker("Show", selection: $store.filter) {
            Text("Kept").tag(TripsListStore.Filter.kept)
            Text("Drafts").tag(TripsListStore.Filter.drafts)
            Text("Recently deleted").tag(TripsListStore.Filter.deleted)
          }
          .pickerStyle(.segmented)
        }
        .listRowBackground(Color.clear)
      }
      if let today = todayTrip {
        Section { TodayBand(trip: today.trip, day: today.day) }.listRowBackground(Color.clear).listRowInsets(EdgeInsets())
      }
      if let loaded = store.loaded, loaded.staleSince != nil {
        Section { CacheChip(loaded: loaded) }.listRowBackground(Color.clear)
      }
      Section {
        ForEach(store.trips, id: \.id) { trip in row(trip) }
      } footer: {
        if store.showsChips, store.filter == .deleted, !store.trips.isEmpty {
          Text("Deleted trips are removed after 30 days.")
        }
      }
    }
    .overlay {
      if !store.isLoading, store.trips.isEmpty { emptyState }
    }
    .settingsStyle("My trips")
    .refreshable { await load() }
    .errorAlert(Binding(get: { store.error }, set: { if $0 == nil { store.clearError() } }))
    .alert(
      "Trip changed",
      isPresented: Binding(get: { store.notice != nil }, set: { if !$0 { store.clearNotice() } })
    ) {
      Button("OK") { store.clearNotice() }
    } message: {
      Text(store.notice ?? "")
    }
    .sheet(item: $renaming) { trip in
      RenameTripSheet(trip: trip) { title in Task { await store.rename(trip, to: title) } }
    }
    .task(id: store.loadKey) { await load() }
  }

  @ViewBuilder private var emptyState: some View {
    if store.showsChips, store.filter == .drafts {
      LociEmptyState(title: "No drafts", message: "Trips you start but do not keep show up here.")
    } else if store.showsChips, store.filter == .deleted {
      LociEmptyState(title: "Nothing deleted", message: "Trips you delete stay here for 30 days.")
    } else {
      LociEmptyState(title: "No trips yet", message: "Save an itinerary or a compare result and it lands here.")
    }
  }

  @ViewBuilder private func row(_ trip: Loci_Trip_TripDraft) -> some View {
    if store.showsChips, store.filter == .deleted {
      content(trip)
        .swipeActions(edge: .trailing) {
          Button("Restore", systemImage: "arrow.uturn.backward") { Task { await store.restore(trip) } }.tint(Color.lociForest)
        }
    } else if store.canAct(on: trip) {
      NavigationLink(value: AppRoute.trip(id: trip.id)) { content(trip) }
        .swipeActions(edge: .trailing) {
          Button("Delete", systemImage: "trash", role: .destructive) { Task { await store.delete(trip) } }
        }
        .swipeActions(edge: .leading) {
          Button("Rename", systemImage: "pencil") { renaming = trip }.tint(Color.lociForest)
        }
        .contextMenu {
          Button("Duplicate", systemImage: "plus.square.on.square") { Task { await store.duplicate(trip) } }
          if trip.hasSavedAt {
            Button("Move to drafts", systemImage: "tray") { Task { await store.setKept(trip, false) } }
          } else {
            Button("Keep", systemImage: "bookmark") { Task { await store.setKept(trip, true) } }
          }
        }
    } else {
      NavigationLink(value: AppRoute.trip(id: trip.id)) { content(trip) }
    }
  }

  private func content(_ trip: Loci_Trip_TripDraft) -> some View {
    VStack(alignment: .leading, spacing: 3) {
      Text(trip.title.isEmpty ? trip.cityName : trip.title).font(.lociHeadline()).foregroundStyle(Color.lociInk)
      HStack {
        Text(trip.cityName)
        Text("^[\(trip.days.count) day](inflect: true)")
        if trip.hasUpdatedAt { Text(trip.updatedAt.date, style: .date) }
      }
      .lociCoordStyle(10)
      if trip.hasOwner {
        Text("Planning with \(trip.owner.shownName)").font(.lociCaption()).foregroundStyle(Color.lociMutedInk)
      }
    }
  }

  private func load() async {
    await store.load()
    if store.allIsFresh { TripPrefetch.scheduleIfNeeded(trips: store.allTrips) }
    await TripDayActivityController.shared.adoptIfRunning(trips: store.allTrips)
  }

  /// The first cached trip with a non-travel day dated today.
  private var todayTrip: (trip: Loci_Trip_TripDraft, day: Loci_Trip_TripDay)? {
    for trip in store.allTrips {
      if let day = DayTimeline.today(in: trip) { return (trip, day) }
    }
    return nil
  }
}
