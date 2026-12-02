import LociConnectProto

/// Delete and Undo for a trip, shared by the list store and the editor so the
/// two cannot drift. The Undo closure holds the client and the id, not a view,
/// so it still works after the page that deleted is gone.
@MainActor enum TripDeletion {
  /// Deletes, drops the trip from the cached lists, calls `leave` (rows go,
  /// the editor pops), tells the lists, then offers Undo. Returns the failure,
  /// if any; nothing else happens then. `afterUndo` runs once Undo succeeded.
  static func delete(
    id: String,
    client: TripTrackingClient,
    cache: LocalCache,
    toasts: ActionToastCenter,
    changes: TripListChanges,
    leave: @MainActor () -> Void,
    afterUndo: @escaping @MainActor () async -> Void = {}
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
      // Home's Today band, prefetch, visit logging and taste fences read "all",
      // and only My trips writes it; refresh it whichever page is showing.
      if let all = try? await client.list(.unspecified, true) {
        try? await TripListCache.store(all, filter: .unspecified, includeMember: true, cache: cache)
      }
      changes.bump()
      await afterUndo()
    }
    return nil
  }
}
