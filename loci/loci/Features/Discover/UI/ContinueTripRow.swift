import LociConnectProto
import SwiftUI

/// Home's trip band when nothing is planned for today: the way back into the
/// next upcoming trip, or the one you kept last.
struct ContinueTripRow: View {
  let pick: ContinueTrip

  private var title: String { pick.trip.title.isEmpty ? pick.trip.cityName : pick.trip.title }

  var body: some View {
    NavigationLink(value: AppRoute.trip(id: pick.trip.id)) {
      HStack(spacing: 12) {
        VStack(alignment: .leading, spacing: 4) {
          Text(pick.kind == .upcoming ? "Next trip" : "Continue your latest trip").lociCoordStyle(10)
          Text(title).font(.lociHeadline(17)).foregroundStyle(Color.lociInk).lineLimit(2)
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
