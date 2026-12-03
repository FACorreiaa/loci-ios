import Foundation
import LociConnectProto
import Observation

/// What the trip screen shows: the trip's Day or its Overview, and the store
/// the Day draws from.
///
/// Where it starts is decided once, from the first copy of the trip in hand.
/// After that only the traveller changes sides: picking an empty day, or
/// removing a day's last stop, stays on Day.
@Observable @MainActor final class TripScreenModel {
  typealias Trip = Loci_Trip_TripDraft

  enum Tab: Hashable {
    case day
    case overview
  }

  let tripID: String
  /// Nil until the first copy of the trip says where to start.
  private(set) var tab: Tab?
  /// Nil while nothing is loaded, and for a trip with no days.
  private(set) var store: LiveDayStore?
  /// The stop Overview opens its swap picker on, once.
  private(set) var swapStopID: String?
  /// Suggestions waiting on the trip, which only Overview shows.
  private(set) var suggestions = 0

  @ObservationIgnored private let environment: LiveDayEnvironment
  /// The day to show, whatever the opening rule says.
  @ObservationIgnored private let dayID: String?

  init(tripID: String, opensOn tab: Tab? = nil, swapStopID: String? = nil, dayID: String? = nil, environment: LiveDayEnvironment) {
    self.tripID = tripID
    self.swapStopID = swapStopID
    self.dayID = dayID
    self.environment = environment
    // A brief's "swap this stop" opens the picker, which lives in Overview.
    self.tab = swapStopID == nil ? tab : .overview
  }

  /// What the Day's other tab is called: how much waits there, when something does.
  var overviewTitle: String {
    suggestions > 0 ? String(localized: "Overview (\(suggestions))") : String(localized: "Overview")
  }

  var overviewSpoken: String {
    guard suggestions > 0 else { return String(localized: "Overview") }
    return String(AttributedString(localized: "Overview, ^[\(suggestions) suggestion](inflect: true) waiting").characters)
  }

  // MARK: Loading

  /// The phone's copy first, then the server's on top of it.
  func load() async {
    guard store == nil else { return }
    if let cache = environment.tripCache {
      let loaded = await cacheThrough(Trip.self, kind: .trip, id: tripID, cache: cache, onCached: { self.adopt($0.value) }) {
        try await self.environment.loadTrip(self.tripID)
      }
      guard let trip = loaded.value else {
        // Nothing to draw a day from. Overview says what went wrong.
        tab = tab ?? .overview
        return
      }
      adopt(trip)
      // The read was answered after an edit made here: the phone's copy goes
      // back to the newer trip.
      if let server = store?.queue.server, server.version > trip.version { await keep(server) }
      // A copy the server did not confirm: ticks are kept, reordering waits.
      store?.setOffline(loaded.staleSince != nil)
    } else {
      if let trip = try? await environment.loadTrip(tripID) { adopt(trip) } else { tab = tab ?? .overview }
      store?.setOffline(environment.isOffline)
    }
    await countSuggestions()
  }

  /// A trip read from the server, here or in Overview. An older version than
  /// the one shown changes nothing.
  func adopt(_ trip: Trip) {
    if let store {
      store.queue.adopt(trip)
      return
    }
    let opening = LiveDayFormat.opening(for: trip)
    let forced = trip.days.first { $0.id == dayID }?.id
    let shown: String?
    switch opening {
    case _ where forced != nil: shown = forced
    case .day(let id): shown = id
    // A trip that opens on Overview still has a Day to switch to, if it has days.
    case .overview: shown = trip.days.min { $0.dayNumber < $1.dayNumber }?.id
    }
    if let shown { makeStore(trip, dayID: shown) }
    if tab == nil { tab = (opening == .overview && forced == nil) || store == nil ? .overview : .day }
  }

  private func makeStore(_ trip: Trip, dayID: String) {
    let store = LiveDayStore(
      trip: trip,
      dayID: dayID,
      client: environment.client,
      marks: environment.marks,
      cache: environment.cache,
      preferences: environment.preferences,
      outbox: environment.outbox
    )
    store.queue.onServerTrip = { [weak self] _, new in
      guard let self else { return }
      Task { await self.keep(new) }
    }
    self.store = store
  }

  /// The phone's copy follows every trip the server returns, so Overview and
  /// the next opening start from it. Never an older one.
  private func keep(_ trip: Trip) async {
    guard let cache = environment.tripCache, let server = store?.queue.server, trip.version >= server.version else { return }
    try? await cache.put(server, kind: .trip, id: tripID)
  }

  /// The Day screen shows no suggestions, so Overview says how many there are.
  private func countSuggestions() async {
    guard let trip = store?.trip, !trip.members.isEmpty || trip.hasOwner else { return }
    if let count = await environment.suggestions(trip.id) { suggestions = count }
  }

  // MARK: Day and Overview

  /// Going to Overview, the order still waiting is saved first. Coming back,
  /// the Day reads the trip again as it appears (`LiveDayStore.start`).
  func show(_ next: Tab) async {
    guard next != tab else { return }
    if next == .overview { await store?.leave() }
    // The swap picker opens once; coming back to Overview must not reopen it.
    if tab == .overview { swapStopID = nil }
    tab = next == .day && store == nil ? .overview : next
    if next == .day { await countSuggestions() }
  }
}
