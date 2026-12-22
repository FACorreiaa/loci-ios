import LociConnectProto
import SwiftProtobuf
import SwiftUI

/// The swipes and context menu of an own trip's row, shared by My trips and
/// Saved › Itineraries. Co-planners and viewers (and an old server) get none.
/// The menu's actions are also VoiceOver actions, which a context menu is not.
private struct TripRowActions: ViewModifier {
  let trip: Loci_Trip_TripDraft
  let store: TripsListStore
  @Binding var renaming: Loci_Trip_TripDraft?

  func body(content: Content) -> some View {
    if store.canAct(on: trip) {
      content
        .swipeActions(edge: .trailing) {
          Button("Delete", systemImage: "trash", role: .destructive) { Task { await store.delete(trip) } }
        }
        .swipeActions(edge: .leading) {
          Button("Rename", systemImage: "pencil") { renaming = trip }.tint(Color.lociForest)
        }
        .contextMenu { menuActions }
        .accessibilityActions { menuActions }
    } else {
      content
    }
  }

  @ViewBuilder private var menuActions: some View {
    Button("Duplicate", systemImage: "plus.square.on.square") { Task { await store.duplicate(trip) } }
    if trip.hasSavedAt {
      Button("Move to drafts", systemImage: "tray") { Task { await store.setKept(trip, false) } }
    } else {
      Button("Keep", systemImage: "bookmark") { Task { await store.setKept(trip, true) } }
    }
  }
}

extension View {
  func tripRowActions(for trip: Loci_Trip_TripDraft, store: TripsListStore, renaming: Binding<Loci_Trip_TripDraft?>) -> some View {
    modifier(TripRowActions(trip: trip, store: store, renaming: renaming))
  }
}

/// A trip row's text: title, city, days and date, how far along it is, and who
/// owns a shared trip.
struct TripRowLabel: View {
  let trip: Loci_Trip_TripDraft
  var progressOn: Bool = EntitlementsStore.shared.tripProgress

  /// "7 of 12 seen" or the finish. Nil with the switch off or nothing ticked.
  nonisolated static func progressLine(_ trip: Loci_Trip_TripDraft, progressOn: Bool, now: Date, timeZone: TimeZone) -> String? {
    progressOn ? TripProgressText.cardLine(trip, now: now, timeZone: timeZone) : nil
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 3) {
      Text(trip.title.isEmpty ? trip.cityName : trip.title).font(.lociHeadline()).foregroundStyle(Color.lociInk)
      HStack {
        Text(trip.cityName)
        Text("^[\(trip.days.count) day](inflect: true)")
        if trip.hasUpdatedAt { Text(trip.updatedAt.date, style: .date) }
      }
      .lociCoordStyle(10)
      if let line = Self.progressLine(trip, progressOn: progressOn, now: Date(), timeZone: .current) {
        Text(line).lociCoordStyle(10)
      }
      if trip.hasOwner {
        Text("Planning with \(trip.owner.shownName)").font(.lociCaption()).foregroundStyle(Color.lociMutedInk)
      }
    }
  }
}
