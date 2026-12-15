import Connect
import LociConnectProto

/// Which of the editor's trip-tracking controls show. Every one is owner-only
/// on the server, so a co-planner, a viewer, a copy the server has not
/// confirmed and an old server get none of them.
nonisolated enum TripEditorGate {
  static func canTrack(trip: Loci_Trip_TripDraft, support: TripTrackingSupport, isConfirmed: Bool = true) -> Bool {
    support == .new && !trip.hasOwner && isConfirmed
  }

  /// Days are added and removed on single-city trips only.
  static func canEditDays(trip: Loci_Trip_TripDraft, support: TripTrackingSupport, isConfirmed: Bool = true) -> Bool {
    canTrack(trip: trip, support: support, isConfirmed: isConfirmed) && trip.cities.count <= 1
  }

  /// A trip keeps at least one day.
  static func canRemoveDay(trip: Loci_Trip_TripDraft) -> Bool { trip.days.count > 1 }

  static func removeDayPrompt(_ day: Loci_Trip_TripDay) -> String {
    let count = day.stops.count
    return "Remove day \(day.dayNumber) and its \(count) \(count == 1 ? "stop" : "stops")?"
  }
}

/// The trip-tracking edits the editor makes: rename, add or remove a day, a
/// stop's note, delete. Each reads the trip as it stands when it runs, so a
/// day id or version always comes from the trip just adopted.
@MainActor final class TripEditorActions {
  enum Outcome: Equatable {
    case done
    /// Nothing was sent: no trip, nothing changed, or the edit no longer applies.
    case unchanged
    /// The trip changed elsewhere. It has been reloaded; the edit was not made.
    case conflict
    case failed(String)

    /// The typed text was not saved, so the sheet comes back with it.
    var keepsDraft: Bool {
      switch self {
      case .conflict, .failed: true
      case .done, .unchanged: false
      }
    }
  }

  static let staleMessage = "This trip changed. Try again."

  private let client: TripTrackingClient
  private let current: () -> Loci_Trip_TripDraft?
  private let adopt: (Loci_Trip_TripDraft) async -> Void
  private let reload: () async -> Void
  private let invalidateFiltered: (() async -> Void)?
  private let toasts: ActionToastCenter
  private let changes: TripListChanges
  private let cache: LocalCache
  private let reloadActivity: @MainActor (Loci_Trip_TripDraft) async -> Void
  private let rebuildWalk: @MainActor (Loci_Trip_TripDraft) async -> Void

  init(
    client: TripTrackingClient = .live,
    current: @escaping () -> Loci_Trip_TripDraft?,
    adopt: @escaping (Loci_Trip_TripDraft) async -> Void,
    reload: @escaping () async -> Void,
    invalidateFiltered: (() async -> Void)? = nil,
    toasts: ActionToastCenter = .shared,
    changes: TripListChanges = .shared,
    cache: LocalCache = .shared,
    reloadActivity: @escaping @MainActor (Loci_Trip_TripDraft) async -> Void = { await TripDayActivityController.shared.reload(trip: $0) },
    rebuildWalk: @escaping @MainActor (Loci_Trip_TripDraft) async -> Void = { await StopWalk.shared.rebuild(from: $0) }
  ) {
    self.client = client
    self.current = current
    self.adopt = adopt
    self.reload = reload
    self.invalidateFiltered = invalidateFiltered
    self.toasts = toasts
    self.changes = changes
    self.cache = cache
    self.reloadActivity = reloadActivity
    self.rebuildWalk = rebuildWalk
  }

  func rename(to title: String) async -> Outcome {
    await edit(touchesLists: true) { trip, client throws(TripRPCError) in
      let next = RenameTripSheet.trimmed(title)
      guard RenameTripSheet.isValid(next), next != trip.title else { return nil }
      return try await client.rename(trip.id, next, trip.version)
    }
  }

  /// The one place the lists are told about a trip the editor just took from
  /// the server (`TripEditorView.adopt` and `reload` call it). The server keeps
  /// a draft on any edit, so a `hasSavedAt` change moves the trip between
  /// lists: the filtered caches go, "all" is refreshed, then the signal bumps,
  /// once. `touchesLists` forces it for a change the lists show with no flip
  /// (a history restore). The Live Activity and a running walk follow every
  /// trip, flip or not, as they do after an applied AI edit. `rebuildsWalk` is false for the
  /// live day's own trips (`LiveDayEnvironment.liveDaySync`): the walk is bound to that store.
  func syncLists(from old: Loci_Trip_TripDraft?, to new: Loci_Trip_TripDraft, touchesLists: Bool = false, rebuildsWalk: Bool = true) async {
    await reloadActivity(new)
    if rebuildsWalk { await rebuildWalk(new) }
    let flipped = old.map { $0.hasSavedAt != new.hasSavedAt } ?? false
    guard flipped || touchesLists else { return }
    if flipped {
      if let invalidateFiltered { await invalidateFiltered() } else { await TripListCache.invalidateFiltered(cache: cache) }
    }
    await TripListCache.refreshAll(using: client, cache: cache)
    changes.bump()
  }

  /// After the last day, as it is on the trip now.
  func addDay() async -> Outcome {
    await edit { trip, client throws(TripRPCError) in
      try await client.addDay(trip.id, trip.days.last?.id, trip.version)
    }
  }

  func removeDay(dayID: String) async -> Outcome {
    await edit { trip, client throws(TripRPCError) in
      guard TripEditorGate.canRemoveDay(trip: trip) else { return nil }
      guard trip.days.contains(where: { $0.id == dayID }) else { throw Self.stale }
      return try await client.removeDay(trip.id, dayID, trip.version)
    }
  }

  /// A note equal to the stop's own sends nothing.
  func setNote(stopID: String, note: String) async -> Outcome {
    await edit { trip, client throws(TripRPCError) in
      guard let stop = trip.days.flatMap(\.stops).first(where: { $0.id == stopID }) else { throw Self.stale }
      guard stop.userNote != note else { return nil }
      return try await client.setStopNote(trip.id, stopID, note, trip.version)
    }
  }

  /// Deletes, leaves the page, then offers Undo (`TripDeletion`, shared with
  /// My trips). Undo tells the lists the trip is back.
  func delete(leave: @MainActor () -> Void) async -> Outcome {
    guard let id = current()?.id else { return .unchanged }
    let failure = await TripDeletion.delete(
      id: id,
      client: client,
      cache: cache,
      toasts: toasts,
      changes: changes,
      leave: leave
    )
    if let failure { return failure.isCancelled ? .unchanged : .failed(failure.message) }
    return .done
  }

  /// Thrown by an edit whose target the trip no longer has.
  private static let stale = TripRPCError(code: .aborted, message: staleMessage)

  private func edit(
    touchesLists: Bool = false,
    _ send: (Loci_Trip_TripDraft, TripTrackingClient) async throws(TripRPCError) -> Loci_Trip_TripDraft?
  ) async -> Outcome {
    guard let start = current() else { return .unchanged }
    do {
      guard var next = try await send(start, client) else { return .unchanged }
      if Task.isCancelled { return .unchanged }
      // Edit responses carry the trip but not who is looking at it.
      if next.viewerRole == .unspecified { next.viewerRole = start.viewerRole }
      // `adopt` tells the lists when the edit flipped kept (`syncLists`). A
      // change the lists show without a flip (rename) tells them here.
      await adopt(next)
      if touchesLists && next.hasSavedAt == start.hasSavedAt { await syncLists(from: start, to: next, touchesLists: true) }
      return .done
    } catch {
      if error.isCancelled || Task.isCancelled { return .unchanged }
      if error.message == Self.staleMessage {
        // The target is gone from the trip: show it as it is now and say so.
        await reload()
        return .failed(Self.staleMessage)
      }
      if error.isVersionConflict {
        await reload()
        return .conflict
      }
      return .failed(error.message)
    }
  }
}
