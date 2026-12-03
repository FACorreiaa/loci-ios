import LociConnectProto

/// Delete and Undo for a trip, shared by the list store and the editor so the
/// two cannot drift. The Undo closure holds the client and the id, not a view,
/// so it still works after the page that deleted is gone.
@MainActor enum TripDeletion {
  /// Deletes, drops the trip from the cached lists, calls `leave` (rows go,
  /// the editor pops), tells the lists, then offers Undo, and ends a Live
  /// Activity running a day of the trip. Returns the failure, if any; nothing
  /// else happens then. A successful Undo bumps the signal again, which is what
  /// brings the trip back to the lists on screen.
  static func delete(
    id: String,
    client: TripTrackingClient,
    cache: LocalCache,
    toasts: ActionToastCenter,
    changes: TripListChanges,
    leave: @MainActor () -> Void,
    runningTripID: @MainActor () -> String? = { TripDayActivityController.shared.runningTripID },
    endActivity: @MainActor () async -> Void = { await TripDayActivityController.shared.end() }
  ) async -> TripRPCError? {
    do {
      try await client.delete(id)
    } catch {
      return error
    }
    await TripListCache.evict(tripID: id, cache: cache)
    leave()
    changes.bump()
    toasts.show("Trip deleted", actionTitle: "Undo") {
      do {
        _ = try await client.restoreDeleted(id)
      } catch {
        // The view that deleted may be gone, so say it with a toast.
        toasts.show("Could not restore the trip")
        return
      }
      await TripListCache.invalidateFiltered(cache: cache)
      // Home's Today band, prefetch, visit logging and taste fences read "all";
      // write it before the bump, whichever page is showing.
      await TripListCache.refreshAll(using: client, cache: cache)
      changes.bump()
    }
    // Undo does not bring the activity back; Start today does.
    if runningTripID() == id { await endActivity() }
    return nil
  }
}
