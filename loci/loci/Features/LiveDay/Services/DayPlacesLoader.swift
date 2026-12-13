import Foundation
import LociConnectProto

/// Reads the searches a trip came from, for the places they found besides
/// its plan (web: routes/trips/[id].tsx loadTripPlaces).
nonisolated struct DayPlacesLoader: Sendable {
  /// None of the trip's searches could be read.
  struct Unavailable: Error {}

  /// A search's answer; nil when it could not be read.
  var answer: @Sendable (_ sessionID: String) async -> Loci_Chat_AiCityResponse?

  /// The server's copy, else the one this phone kept when it ran the search.
  static let live = Self { id in
    if let session = await SearchSessionController.liveSession(id) { return session.currentItinerary }
    return SearchStore().loadResult(for: SessionLink(destination: .itinerary, sessionId: id))?.itinerary
  }

  /// The searches behind a trip, the first one first. Empty for a trip made
  /// by hand, and for anyone but the owner: the server leaves them out.
  static func sessions(of trip: Loci_Trip_TripDraft) -> [String] {
    var seen: Set<String> = []
    return ([trip.sourceSessionID] + trip.cities.map(\.sessionID)).filter { !$0.isEmpty && seen.insert($0).inserted }
  }

  /// One city's search that fails leaves the others; all of them failing is
  /// said, rather than "found nothing".
  func places(for trip: Loci_Trip_TripDraft) async throws -> [DayPlace] {
    let sessions = Self.sessions(of: trip)
    let answers = await withTaskGroup(of: (Int, Loci_Chat_AiCityResponse?).self) { group in
      for (index, id) in sessions.enumerated() {
        group.addTask { (index, await answer(id)) }
      }
      var answers = [Loci_Chat_AiCityResponse?](repeating: nil, count: sessions.count)
      for await (index, answer) in group { answers[index] = answer }
      return answers.compactMap(\.self)
    }
    if answers.isEmpty, !sessions.isEmpty { throw Unavailable() }
    return DayPlaces.unique(answers.flatMap(DayPlaces.found))
  }
}
