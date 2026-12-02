import Connect
import Foundation
import LociConnectProto
import Observation

/// My trips: the Kept, Drafts and Recently deleted lists, and the row actions.
/// On a server without trip tracking it is today's single list ("all") and the
/// view shows no chips and no actions.
@MainActor @Observable
final class TripsListStore {
  enum Filter: Hashable, CaseIterable {
    case kept, drafts, deleted

    var wire: Loci_Trip_TripListFilter {
      switch self {
      case .kept: .kept
      case .drafts: .drafts
      case .deleted: .deleted
      }
    }

    /// Kept and drafts include trips shared with the user; deleted is owner-only.
    var includesMember: Bool { self != .deleted }
  }

  var filter: Filter = .kept
  private(set) var trips: [Loci_Trip_TripDraft] = []
  /// The unfiltered list with shared trips ("all"): feeds the Today band.
  private(set) var allTrips: [Loci_Trip_TripDraft] = []
  /// True when the last `allTrips` came from the server rather than the phone's copy.
  private(set) var allIsFresh = false
  private(set) var loaded: Loaded<Loci_Trip_ListTripsResponse>?
  private(set) var isLoading = true
  private(set) var notice: String?
  private(set) var error: String?

  private let client: TripTrackingClient
  private let tracking: TripTrackingStore
  private let toasts: ActionToastCenter
  private let cache: LocalCache

  init(client: TripTrackingClient, tracking: TripTrackingStore, toasts: ActionToastCenter, cache: LocalCache = .shared) {
    self.client = client
    self.tracking = tracking
    self.toasts = toasts
    self.cache = cache
  }

  /// Chips and row actions exist only on a server that has trip tracking.
  var showsChips: Bool { tracking.support == .new }

  /// Changes when the list must be loaded again: a new chip, or the probe finishing.
  var loadKey: String { "\(filter)-\(tracking.support)" }

  /// Own trips only; a co-planner or viewer gets no actions.
  func canAct(on trip: Loci_Trip_TripDraft) -> Bool { showsChips && !trip.hasOwner }

  func clearNotice() { notice = nil }
  func clearError() { error = nil }

  // MARK: Loading

  /// The phone's copy first, then the server; offline keeps the copy and says so.
  func load() async {
    isLoading = trips.isEmpty
    if showsChips {
      await loadList(filter: filter.wire, includeMember: filter.includesMember, shown: true)
      // Home's Today band, prefetch, visit logging and taste fences read "all".
      await loadList(filter: .unspecified, includeMember: true, shown: false)
    } else {
      await loadList(filter: .unspecified, includeMember: true, shown: true)
    }
    isLoading = false
  }

  /// `shown` lists fill the screen; the other one only refreshes "all".
  private func loadList(filter: Loci_Trip_TripListFilter, includeMember: Bool, shown: Bool) async {
    let isAll = filter == .unspecified && includeMember
    let client = client
    let result = await cacheThrough(
      Loci_Trip_ListTripsResponse.self,
      kind: .trips,
      id: TripListCache.id(filter, includeMember: includeMember),
      cache: cache,
      onCached: { [weak self] copy in
        guard let self, shown else { return }
        // A chip change must not flash the previous chip's rows.
        trips = copy.value.trips
        if isAll { allTrips = copy.value.trips }
      }
    ) {
      do {
        var response = Loci_Trip_ListTripsResponse()
        response.trips = try await client.list(filter, includeMember)
        return response
      } catch let failure as TripRPCError {
        throw Self.apiError(failure)
      }
    }
    if isAll {
      if let value = result.value { allTrips = value.trips }
      if case .fresh = result { allIsFresh = true } else { allIsFresh = false }
    }
    guard shown else { return }
    loaded = result
    if let value = result.value {
      trips = value.trips
    } else if case .missing(let reason) = result {
      trips = []
      error = reason.userMessage
    }
  }

  private static func apiError(_ failure: TripRPCError) -> APIError {
    switch failure.code {
    case .unavailable, .deadlineExceeded: .network(failure.message)
    default: .custom(failure.message)
    }
  }

  // MARK: Row actions

  /// Fetches the trip first and renames against that version, so a stale list
  /// row cannot trip the conflict check. A conflict that still happens reloads.
  func rename(_ trip: Loci_Trip_TripDraft, to title: String) async {
    guard canAct(on: trip) else { return }
    do {
      let current = try await client.get(trip.id)
      _ = try await client.rename(trip.id, title, current.version)
      await TripListCache.invalidateFiltered(cache: cache)
      await load()
    } catch {
      if error.isVersionConflict {
        await load()
        notice = "This trip changed. Try again."
      } else {
        fail(error)
      }
    }
  }

  /// Copies the trip. If the copy call fails the server may still have made it,
  /// so the list is reloaded and nothing is retried.
  func duplicate(_ trip: Loci_Trip_TripDraft) async {
    guard canAct(on: trip) else { return }
    do {
      _ = try await client.copy(trip.id)
      await TripListCache.invalidateFiltered(cache: cache)
      await load()
    } catch {
      await TripListCache.invalidateFiltered(cache: cache)
      await load()
      fail(error)
    }
  }

  /// Deletes, then offers Undo. The Undo closure holds this store and the trip
  /// id, not a view, so it still works after the editor that deleted is gone.
  func delete(_ trip: Loci_Trip_TripDraft) async {
    guard canAct(on: trip) else { return }
    let id = trip.id
    do {
      try await client.delete(id)
    } catch {
      fail(error)
      return
    }
    await TripListCache.evict(tripID: id, cache: cache)
    trips.removeAll { $0.id == id }
    allTrips.removeAll { $0.id == id }
    toasts.show("Trip deleted", actionTitle: "Undo") { [self] in
      await undoDelete(id)
    }
  }

  private func undoDelete(_ id: String) async {
    do {
      _ = try await client.restoreDeleted(id)
    } catch {
      fail(error)
      return
    }
    await TripListCache.invalidateFiltered(cache: cache)
    await load()
  }

  func restore(_ trip: Loci_Trip_TripDraft) async {
    guard canAct(on: trip) else { return }
    do {
      _ = try await client.restoreDeleted(trip.id)
    } catch {
      fail(error)
      return
    }
    trips.removeAll { $0.id == trip.id }
    await TripListCache.invalidateFiltered(cache: cache)
    await load()
  }

  /// Keeps a draft or moves a kept trip back to drafts; reloads the current
  /// chip and "all".
  func setKept(_ trip: Loci_Trip_TripDraft, _ kept: Bool) async {
    guard canAct(on: trip) else { return }
    do {
      _ = try await client.setKept(trip.id, kept)
    } catch {
      fail(error)
      return
    }
    await TripListCache.invalidateFiltered(cache: cache)
    await load()
  }

  private func fail(_ failure: TripRPCError) {
    if failure.isCancelled { return }
    error = failure.message
  }
}
