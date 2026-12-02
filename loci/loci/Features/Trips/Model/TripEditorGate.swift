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
  }

  private let client: TripTrackingClient
  private let current: () -> Loci_Trip_TripDraft?
  private let adopt: (Loci_Trip_TripDraft) async -> Void
  private let reload: () async -> Void
  private let invalidateFiltered: () async -> Void
  private let evict: (String) async -> Void
  private let toasts: ActionToastCenter

  init(
    client: TripTrackingClient = .live,
    current: @escaping () -> Loci_Trip_TripDraft?,
    adopt: @escaping (Loci_Trip_TripDraft) async -> Void,
    reload: @escaping () async -> Void,
    invalidateFiltered: @escaping () async -> Void = { await TripListCache.invalidateFiltered() },
    evict: @escaping (String) async -> Void = { await TripListCache.evict(tripID: $0) },
    toasts: ActionToastCenter = .shared
  ) {
    self.client = client
    self.current = current
    self.adopt = adopt
    self.reload = reload
    self.invalidateFiltered = invalidateFiltered
    self.evict = evict
    self.toasts = toasts
  }

  func rename(to title: String) async -> Outcome {
    await edit { trip, client throws(TripRPCError) in
      let next = RenameTripSheet.trimmed(title)
      guard RenameTripSheet.isValid(next), next != trip.title else { return nil }
      return try await client.rename(trip.id, next, trip.version)
    }
  }

  /// After the last day, as it is on the trip now.
  func addDay() async -> Outcome {
    await edit { trip, client throws(TripRPCError) in
      try await client.addDay(trip.id, trip.days.last?.id, trip.version)
    }
  }

  func removeDay(dayID: String) async -> Outcome {
    await edit { trip, client throws(TripRPCError) in
      guard TripEditorGate.canRemoveDay(trip: trip), trip.days.contains(where: { $0.id == dayID }) else { return nil }
      return try await client.removeDay(trip.id, dayID, trip.version)
    }
  }

  /// A note equal to the stop's own sends nothing.
  func setNote(stopID: String, note: String) async -> Outcome {
    await edit { trip, client throws(TripRPCError) in
      guard let stop = trip.days.flatMap(\.stops).first(where: { $0.id == stopID }), stop.userNote != note else { return nil }
      return try await client.setStopNote(trip.id, stopID, note, trip.version)
    }
  }

  /// Deletes, drops the trip from the cached lists, leaves the page, then
  /// offers Undo. Undo holds the client and the id, not the page.
  func delete(leave: @MainActor () -> Void) async -> Outcome {
    guard let id = current()?.id else { return .unchanged }
    do {
      try await client.delete(id)
    } catch {
      return error.isCancelled ? .unchanged : .failed(error.message)
    }
    await evict(id)
    leave()
    let client = client
    let invalidate = invalidateFiltered
    let toasts = toasts
    toasts.show("Trip deleted", actionTitle: "Undo") {
      do {
        _ = try await client.restoreDeleted(id)
      } catch {
        toasts.show("Could not restore the trip")
        return
      }
      await invalidate()
    }
    return .done
  }

  private func edit(
    _ send: (Loci_Trip_TripDraft, TripTrackingClient) async throws(TripRPCError) -> Loci_Trip_TripDraft?
  ) async -> Outcome {
    guard let start = current() else { return .unchanged }
    do {
      guard var next = try await send(start, client) else { return .unchanged }
      if Task.isCancelled { return .unchanged }
      // Edit responses carry the trip but not who is looking at it.
      if next.viewerRole == .unspecified { next.viewerRole = start.viewerRole }
      await adopt(next)
      // The server keeps a draft on any edit, which moves it between lists.
      if next.hasSavedAt != start.hasSavedAt { await invalidateFiltered() }
      return .done
    } catch {
      if error.isCancelled || Task.isCancelled { return .unchanged }
      if error.isVersionConflict {
        await reload()
        return .conflict
      }
      return .failed(error.message)
    }
  }
}
