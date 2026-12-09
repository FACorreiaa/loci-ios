import LociConnectProto
import SwiftUI

/// A search's results. One city is ResultsPage as it always was; several are
/// a city picker over each city's own ResultsPage, with "All days" showing
/// every city in turn and the travel between them. A trip turn typed on the
/// page draws its cards above them.
struct MultiCityResults: View {
  let state: SearchState
  var onRerun: (String) -> Void = { _ in }
  @State private var selection: Int?

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      // A trip edit typed on this page, live or restored from disk: above the page it changed.
      if let sessionId = state.sessionId {
        TripTurnCards(surface: .results(sessionId: sessionId), pageQuery: state.query)
      }
      results
    }
  }

  @ViewBuilder private var results: some View {
    if state.isMultiCity {
      VStack(alignment: .leading, spacing: 12) {
        StopPicker(stops: state.stops, selection: $selection)
        if let outline = state.route?.outline, !outline.isEmpty {
          Text(outline).font(.lociCaption()).foregroundStyle(Color.lociMutedInk)
        }
        if let dropped = state.route?.dropped, !dropped.isEmpty {
          Text("Left out: \(dropped.map { "\($0.cityName) (\($0.reason))" }.joined(separator: "; "))")
            .font(.lociCaption(11)).foregroundStyle(Color.lociMutedInk)
        }
        if let index = selection, let stop = state.stops.first(where: { $0.index == index }) {
          city(stop)
        } else {
          ForEach(state.stops, id: \.index) { stop in
            Text(stop.cityName).font(.lociTitle(20)).foregroundStyle(Color.lociInk).padding(.top, 8).accessibilityAddTraits(.isHeader)
            city(stop)
            if let leg = legAfter(stop) { LegRowView(leg: leg) }
          }
        }
      }
    } else {
      ResultsPage(state: state, onRerun: onRerun)
    }
  }

  @ViewBuilder private func city(_ stop: StopResult) -> some View {
    if let error = stop.error {
      FailureRail(message: error, canRetry: true) { onRerun("\(state.query) in \(stop.cityName)") }
    } else {
      ResultsPage(state: stop.state, onRerun: onRerun, editsTrip: false)
    }
  }

  /// The move out of this city: the leg that leaves on its last day.
  private func legAfter(_ stop: StopResult) -> Loci_Trip_TripLeg? {
    guard let last = stop.dayNumbers.last else { return nil }
    return state.route?.legs.first { $0.fromName == stop.cityName && Int($0.afterDay) == last }
  }
}
