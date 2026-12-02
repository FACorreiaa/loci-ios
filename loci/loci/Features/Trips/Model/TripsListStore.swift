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
  /// The chip `trips` was loaded for.
  private var shownFilter: Filter?
  private(set) var loaded: Loaded<Loci_Trip_ListTripsResponse>?
  private(set) var isLoading = true
  private(set) var notice: String?
  private(set) var error: String?

  /// Runs after a row action changed the server's lists, for a screen that
  /// shows its own copy of them (Saved).
  var onMutation: (@MainActor () async -> Void)?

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
    let requested = filter
    // Rows belong to one chip; a chip change must not show the old chip's rows.
    if shownFilter != requested {
      trips = []
      shownFilter = nil
    }
    isLoading = trips.isEmpty
    if showsChips {
      await loadList(filter: requested.wire, includeMember: requested.includesMember, shown: requested)
      guard isCurrent(requested) else { return }
      // Home's Today band, prefetch, visit logging and taste fences read "all".
      await loadList(filter: .unspecified, includeMember: true, shown: nil)
    } else {
      await loadList(filter: .unspecified, includeMember: true, shown: requested)
    }
    if isCurrent(requested) { isLoading = false }
  }

  /// False once the load was cancelled or the user picked another chip.
  private func isCurrent(_ requested: Filter) -> Bool { !Task.isCancelled && filter == requested }

  /// A list with a `shown` chip fills the screen; `nil` only refreshes "all".
  private func loadList(filter: Loci_Trip_TripListFilter, includeMember: Bool, shown: Filter?) async {
    let isAll = filter == .unspecified && includeMember
    let client = client
    let result = await cacheThrough(
      Loci_Trip_ListTripsResponse.self,
      kind: .trips,
      id: TripListCache.id(filter, includeMember: includeMember),
      cache: cache,
      onCached: { [weak self] copy in
        guard let self, !Task.isCancelled else { return }
        if isAll { allTrips = copy.value.trips }
        guard let shown, self.filter == shown else { return }
        trips = copy.value.trips
        shownFilter = shown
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
    // A cancelled or superseded load must not write: cacheThrough would hand
    // back its cancellation as an error or as another chip's stale copy.
    guard !Task.isCancelled else { return }
    if isAll {
      if let value = result.value { allTrips = value.trips }
      if case .fresh = result { allIsFresh = true } else { allIsFresh = false }
    }
    guard let shown, self.filter == shown else { return }
    loaded = result
    shownFilter = shown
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
      await onMutation?()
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
      await onMutation?()
    } catch {
      await TripListCache.invalidateFiltered(cache: cache)
      await load()
      await onMutation?()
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
    await onMutation?()
  }

  private func undoDelete(_ id: String) async {
    do {
      _ = try await client.restoreDeleted(id)
    } catch {
      // The view that deleted may be gone, so say it with a toast.
      toasts.show("Could not restore the trip")
      return
    }
    await TripListCache.invalidateFiltered(cache: cache)
    await load()
    await onMutation?()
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
    await onMutation?()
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
    await onMutation?()
  }

  private func fail(_ failure: TripRPCError) {
    if failure.isCancelled { return }
    error = failure.message
  }
}
