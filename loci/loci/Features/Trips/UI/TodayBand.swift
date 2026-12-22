import LociConnectProto
import SwiftUI

/// "Today" above the trips list when a cached trip has a day dated today:
/// the city, the first stops, and the way into the Live Activity.
struct TodayBand: View {
  let trip: Loci_Trip_TripDraft
  let day: Loci_Trip_TripDay
  /// From the trips list's own load: the phone could not reach the server.
  var isOffline = false

  /// OPEN stops first in day order, then the rest, at most three: a ticked stop never leads.
  static func listed(_ day: Loci_Trip_TripDay) -> [Loci_Trip_TripStop] {
    let open = FixDayGate.openStops(day)
    let openIDs = Set(open.map(\.id))
    return Array((open + day.stops.filter { !openIDs.contains($0.id) }).prefix(3))
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("Today · \(day.cityName.isEmpty ? trip.cityName : day.cityName)").lociCoordStyle(10)
      Text(trip.title.isEmpty ? "Day \(day.dayNumber)" : trip.title).font(.lociHeadline(17)).foregroundStyle(Color.lociInk)
      ForEach(Self.listed(day), id: \.id) { stop in
        Label(stop.name, systemImage: "mappin").font(.lociCaption(13)).foregroundStyle(Color.lociMutedInk).lineLimit(1)
      }
      // The chips adopt nothing here: the applier's cache write and list bump refresh the band.
      TodayControls(trip: trip, day: day, showsOpen: true, isOffline: isOffline)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .lociCard()
  }
}

/// Start / Next / Done for the trip-day activity; shared by the band and the
/// editor's day header.
struct TodayControls: View {
  let trip: Loci_Trip_TripDraft
  let day: Loci_Trip_TripDay
  var showsOpen = false
  var isOffline = false
  var onFixed: ((Loci_Trip_TripDraft) async -> Void)?
  var current: (() -> Loci_Trip_TripDraft)?
  var beforeFlush: () async -> Void = {}
  private let controller = TripDayActivityController.shared
  /// The iPhone app running on an Apple silicon Mac: there is no Lock Screen
  /// to follow a day from, so the band lists the stops and offers no start.
  private static let runsOnMac = ProcessInfo.processInfo.isiOSAppOnMac

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 8) {
        if controller.isRunning, controller.running?.dayId == day.id {
          if showsOpen { NavigationLink(value: AppRoute.trip(id: trip.id)) { Label("Open today", systemImage: "arrow.right.circle") } }
          Button("Next", systemImage: "forward.end") { Task { await controller.advance() } }
          Button("Done", systemImage: "checkmark") { Task { await controller.end() } }
        } else if !Self.runsOnMac {
          Button("Start today", systemImage: "play.fill") { Task { await controller.start(trip: trip, day: day) } }
            .disabled(!controller.liveActivitiesEnabled)
        }
      }
      .buttonStyle(MusePillButtonStyle())
      if !controller.liveActivitiesEnabled, !Self.runsOnMac {
        Text("Turn on Live Activities for Lugarly in Settings to follow the day from the Lock Screen.")
          .font(.lociCaption(11)).foregroundStyle(Color.lociMutedInk)
      } else if !controller.isRunning, let startError = controller.startError {
        Text(startError).font(.lociCaption(11)).foregroundStyle(Color.lociDestructive)
      }
      // Mounted only when the gate gives a role: switch off adds no container, padding or divider.
      if Self.fixRole(trip: trip, day: day, switchOn: EntitlementsStore.shared.fixMyDay) != nil {
        FixDayChips(
          trip: trip,
          day: day,
          host: Self.fixHost(
            trip: trip,
            day: day,
            isOffline: isOffline,
            onFixed: onFixed,
            current: current,
            beforeFlush: beforeFlush
          )
        )
      }
    }
  }
}
