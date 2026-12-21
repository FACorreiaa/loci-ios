import LociConnectProto
import SwiftUI

/// Home's trip band when nothing is planned for today: the way back into the
/// next upcoming trip, the one left unfinished, or the one you kept last.
struct ContinueTripRow: View {
  let pick: ContinueTrip

  private var title: String { pick.trip.title.isEmpty ? pick.trip.cityName : pick.trip.title }

  private var kicker: Text {
    switch pick.kind {
    case .upcoming: Text("Next trip")
    case .pickUp: Text(TripProgressCopy.pickUp)
    case .latestKept: Text("Continue your latest trip")
    }
  }

  /// An unfinished trip opens on its Overview, whose header starts the walk:
  /// the band never does, and never lands on Day 1.
  nonisolated static func route(for pick: ContinueTrip) -> AppRoute {
    .trip(id: pick.trip.id, showsOverview: pick.kind == .pickUp)
  }

  var body: some View {
    NavigationLink(value: Self.route(for: pick)) {
      HStack(spacing: 12) {
        VStack(alignment: .leading, spacing: 4) {
          kicker.lociCoordStyle(10)
          Text(title).font(.lociHeadline(17)).foregroundStyle(Color.lociInk).lineLimit(2)
          if pick.kind == .pickUp { Text(TripProgressCopy.left(pick.left)).lociCoordStyle(10) }
        }
        Spacer(minLength: 0)
        Image(systemName: "chevron.right").font(.footnote).foregroundStyle(Color.lociMutedInk).accessibilityHidden(true)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .lociCard(padding: 14)
    }
    .buttonStyle(.plain)
  }
}
