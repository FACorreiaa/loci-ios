import SwiftUI

/// Every stop of the day with where it stands; tap one to walk there.
struct WalkStopList: View {
  let walk: StopWalk
  /// Said of a stop that has no state of its own to show.
  var note: (String) -> String? = { _ in nil }
  let onPick: (Int) -> Void

  @ScaledMetric(relativeTo: .subheadline) private var numberWidth = 24

  var body: some View {
    NavigationStack {
      List(walk.stops.enumerated(), id: \.element.id) { i, stop in
        Button {
          onPick(i)
        } label: {
          HStack(spacing: 12) {
            Text("\(i + 1)").font(.lociHeadline(14)).frame(minWidth: numberWidth)
            Text(stop.name).foregroundStyle(Color.lociInk).strikethrough(walk.skipped.contains(i))
            Spacer()
            Text(status(i)).lociCoordStyle(10)
          }
        }
      }
      .navigationTitle(walk.day?.title ?? "Stops")
      .navigationBarTitleDisplayMode(.inline)
    }
  }

  private func status(_ i: Int) -> String {
    if walk.visited.contains(i) { return "Done" }
    if walk.skipped.contains(i) { return "Skipped" }
    if i == walk.index, walk.phase == .walking { return "Walking" }
    if i == walk.upcoming, walk.phase == .arrived { return "Next" }
    return walk.stops.indices.contains(i) ? note(walk.stops[i].id) ?? "" : ""
  }
}
