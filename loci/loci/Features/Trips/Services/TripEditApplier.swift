import Foundation
import LociConnectProto
import Observation

/// How a stop row shows that Loci touched it.
nonisolated enum StopHighlight: Equatable, Sendable { case added, changed }

/// The stops an applied AI edit added or changed, per trip, for ten minutes.
@MainActor @Observable final class TripEditHighlights {
  static let shared = TripEditHighlights()
  static let lifetime: Duration = .seconds(600)

  private struct Entry {
    let added: [String]
    let changed: [String]
    let version: Int64
    let since: Date
  }

  private var entries: [String: Entry] = [:]
  @ObservationIgnored private let now: () -> Date

  init(now: @escaping () -> Date = Date.init) { self.now = now }

  func set(tripID: String, added: [String], changed: [String], version: Int64) {
    entries[tripID] = Entry(added: added, changed: changed, version: version, since: now())
  }

  func clear(tripID: String) { entries[tripID] = nil }

  /// Nil once expired. A stop in both lists is `.added`.
  func kind(tripID: String, stopID: String) -> StopHighlight? {
    guard let entry = live(tripID) else { return nil }
    if entry.added.contains(stopID) { return .added }
    return entry.changed.contains(stopID) ? .changed : nil
  }

  /// The trip version the rings belong to; nil once expired.
  func version(_ tripID: String) -> Int64? { live(tripID)?.version }

  /// The first highlighted stop id, for the scroll; nil once expired.
  func first(_ tripID: String) -> String? {
    guard let entry = live(tripID) else { return nil }
    return entry.added.first ?? entry.changed.first
  }

  private func live(_ tripID: String) -> Entry? {
    guard let entry = entries[tripID] else { return nil }
    return now().timeIntervalSince(entry.since) < Self.lifetime / .seconds(1) ? entry : nil
  }
}

/// Undo of an applied AI edit, per edit key. The card and the toast both call
/// `undo`, and the state lives here, so they cannot disagree.
@MainActor @Observable final class TripEditUndo {
  /// Nonisolated: the card layout compares it off the main actor.
  nonisolated enum Status: Equatable, Sendable { case idle, undoing, undone, stale, failed }

  static let shared = TripEditUndo()

  private var statuses: [String: Status] = [:]

  @ObservationIgnored private let client: TripTrackingClient
  @ObservationIgnored private let cache: LocalCache
  @ObservationIgnored private let toasts: ActionToastCenter
  @ObservationIgnored private let changes: TripListChanges
  @ObservationIgnored private let highlights: TripEditHighlights
  @ObservationIgnored private let tripChanged: @MainActor () -> Void

  init(
    client: TripTrackingClient = .live,
    cache: LocalCache = .shared,
    toasts: ActionToastCenter = .shared,
    changes: TripListChanges = .shared,
    highlights: TripEditHighlights = .shared,
    tripChanged: @escaping @MainActor () -> Void = { AskLociController.shared.tripChanged() }
  ) {
    self.client = client
    self.cache = cache
    self.toasts = toasts
    self.changes = changes
    self.highlights = highlights
    self.tripChanged = tripChanged
  }

  func status(_ key: String) -> Status { statuses[key] ?? .idle }

  /// Restores the version before the edit, against the version it made.
  func undo(_ edit: TripEditModel) async {
    guard status(edit.key) == .idle || status(edit.key) == .failed else { return }
    // Ruling 4: set before the first await, so a second tap finds it.
    statuses[edit.key] = .undoing
    let restored: Loci_Trip_TripDraft
    do {
      restored = try await client.restoreVersion(edit.tripID, edit.priorVersion, edit.appliedVersion)
    } catch {
      // Ruling 8: the code decides, never the message.
      if error.isVersionConflict {
        statuses[edit.key] = .stale
        toasts.show(TripEditCopy.toastStale)
      } else {
        statuses[edit.key] = .failed
      }
      return
    }
    statuses[edit.key] = .undone
    try? await cache.put(restored, kind: .trip, id: edit.tripID)
    await TripListCache.refreshAll(using: client, cache: cache)
    changes.bump()
    tripChanged()
    highlights.clear(tripID: edit.tripID)
    toasts.show(TripEditCopy.toastUndone)
  }
}

/// Writes an applied AI edit into the trip cache and tells the app, once per edit.
@MainActor final class TripEditApplier {
  static let live = TripEditApplier()

  private let undo: TripEditUndo
  private let client: TripTrackingClient
  private let cache: LocalCache
  private let toasts: ActionToastCenter
  private let changes: TripListChanges
  private let highlights: TripEditHighlights
  private let tripChanged: @MainActor () -> Void
  /// Edit keys already announced: a replay of the same request shows nothing again.
  private var announced: Set<String> = []

  init(
    undo: TripEditUndo = .shared,
    client: TripTrackingClient = .live,
    cache: LocalCache = .shared,
    toasts: ActionToastCenter = .shared,
    changes: TripListChanges = .shared,
    highlights: TripEditHighlights = .shared,
    tripChanged: @escaping @MainActor () -> Void = { AskLociController.shared.tripChanged() }
  ) {
    self.undo = undo
    self.client = client
    self.cache = cache
    self.toasts = toasts
    self.changes = changes
    self.highlights = highlights
    self.tripChanged = tripChanged
  }

  func applied(_ edit: TripEditModel) async {
    guard edit.state == .applied, let trip = edit.trip else { return }
    // Ruling 3: a replay carries the trip as it was then; never overwrite a newer copy.
    let cached = await cache.get(Loci_Trip_TripDraft.self, kind: .trip, id: edit.tripID)
    if cached.map({ trip.version >= $0.value.version }) ?? true {
      try? await cache.put(trip, kind: .trip, id: edit.tripID)
    }
    // Checked and inserted with no await between, so two overlapping calls announce once.
    guard undo.status(edit.key) == .idle, announced.insert(edit.key).inserted else { return }
    // As `TripEditorActions.syncLists`: "all" first, then the signal.
    await TripListCache.refreshAll(using: client, cache: cache)
    changes.bump()
    tripChanged()
    // The card's Undo may have run during the fetch: then no rings and no
    // "Trip updated" over its "Change undone".
    guard undo.status(edit.key) == .idle else { return }
    highlights.set(tripID: edit.tripID, added: edit.added.map(\.id), changed: edit.changed.map(\.id), version: edit.appliedVersion)
    guard edit.canUndo else { return }
    let undo = undo
    toasts.show(TripEditCopy.tripUpdated, actionTitle: TripEditCopy.undo) { await undo.undo(edit) }
  }
}
