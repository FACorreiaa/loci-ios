import LociConnectProto
import Observation

/// What a search's page shows (web: lib/trips/live-day-host.ts itineraryScreen).
nonisolated enum ResultsScreen: Equatable, Sendable {
  /// The answer as it always was, with no way to a day: while it streams,
  /// before the trip behind it has been read (or when there is none), and for
  /// anything that is not one city's itinerary.
  case page
  /// The trip's live day.
  case day
  /// The answer, with the way back to the day.
  case overview
}

/// The live day of the trip the server kept for a finished itinerary. The
/// page stays the answer until that trip has loaded; then it is the trip's
/// Day, and the answer is its Overview.
@Observable @MainActor final class ResultsDay {
  private(set) var trip: TripScreenModel?
  /// The answer `trip` is the trip of (`key`).
  private var loadedKey = ""

  @ObservationIgnored let environment: LiveDayEnvironment

  init(environment: LiveDayEnvironment = .live) { self.environment = environment }

  /// What to look the trip up by; empty while the page must stay as it is. A
  /// hotel comparison's answer is its report, not a day.
  nonisolated static func key(_ state: SearchState?) -> String {
    guard let state, state.destination == .itinerary, state.hasPlaceResult, !state.isActive, !state.isMultiCity,
      state.hotelReport == nil, state.comparisonVerdict == nil
    else { return "" }
    return "\(state.savedTripID ?? "")|\(state.sessionId ?? "")"
  }

  func screen(_ state: SearchState?) -> ResultsScreen {
    let key = Self.key(state)
    guard !key.isEmpty, key == loadedKey, let trip else { return .page }
    return trip.tab == .day ? .day : .overview
  }

  /// Finds the trip and loads its day: by its id when the answer named one,
  /// else by the session (an itinerary reopened, or made on another device).
  /// A traveller who went to the answer, or who is in the middle of something
  /// on it (`isBusy`), is left there.
  func load(_ state: SearchState?, isBusy: () -> Bool) async {
    let key = Self.key(state)
    guard !key.isEmpty, let state, !environment.accountID().isEmpty,
      let id = await tripID(state), !Task.isCancelled
    else { return }
    if let trip, trip.tripID == id {
      // A follow-up may have changed it.
      loadedKey = key
      await trip.store?.reload()
      return
    }
    let next = TripScreenModel(
      tripID: id,
      opensOn: trip?.tab == .overview ? .overview : nil,
      environment: environment,
      // Only the trip's own screen opens the walk over what is left.
      resumeLeftCity: { _ in nil }
    )
    await next.load()
    guard !Task.isCancelled, next.store != nil else { return }
    if isBusy() { await next.show(.overview) }
    trip = next
    loadedKey = key
  }

  func show(_ tab: TripScreenModel.Tab) async { await trip?.show(tab) }

  private func tripID(_ state: SearchState) async -> String? {
    if let id = state.savedTripID, !id.isEmpty { return id }
    guard let session = state.sessionId, !session.isEmpty else { return nil }
    return try? await environment.client.tripForSession(session)?.id
  }
}
