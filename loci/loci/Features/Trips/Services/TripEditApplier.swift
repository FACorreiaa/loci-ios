import Foundation
import LociConnectProto
import Observation

/// How a stop row shows that Loci touched it.
nonisolated enum StopHighlight: Equatable, Sendable { case added, changed }

/// The stops an applied AI edit added or changed, per trip, for ten minutes.
/// An entry is removed when its time runs out, so every row that reads it
/// redraws then, not only when something else happens to redraw the page.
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
  /// Each entry's removal when its ten minutes are up; replaced with the entry.
  @ObservationIgnored private var expiries: [String: Task<Void, Never>] = [:]
  @ObservationIgnored private let now: () -> Date
  @ObservationIgnored private let sleep: @Sendable (Duration) async -> Void

  init(now: @escaping () -> Date = Date.init, sleep: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }) {
    self.now = now
    self.sleep = sleep
  }

  func set(tripID: String, added: [String], changed: [String], version: Int64) {
    entries[tripID] = Entry(added: added, changed: changed, version: version, since: now())
    expiries[tripID]?.cancel()
    let sleep = sleep
    expiries[tripID] = Task { [weak self] in
      await sleep(Self.lifetime)
      // A newer edit replaced this entry, and its own removal is scheduled.
      guard !Task.isCancelled else { return }
      self?.clear(tripID: tripID)
    }
  }

  func clear(tripID: String) {
    entries[tripID] = nil
    expiries.removeValue(forKey: tripID)?.cancel()
  }

  /// The rings belong to the trip as the AI left it: the first edit after it
  /// (a newer version on screen) ends them. An older copy, shown while the
  /// edited trip loads, leaves them waiting.
  func clearIfEdited(tripID: String, shownVersion: Int64) {
    guard let version = version(tripID), shownVersion > version else { return }
    clear(tripID: tripID)
  }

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

/// What an edit's analytics say about it: how many stops, never which or any words.
extension TripEditModel {
  var analyticsCounts: [String: Any] { ["added": added.count, "changed": changed.count, "unresolved": unresolved.count] }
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
  @ObservationIgnored private let capture: @MainActor (AnalyticsEvent, [String: Any]) -> Void
  @ObservationIgnored private let reloadActivity: @MainActor (Loci_Trip_TripDraft) async -> Void
  @ObservationIgnored private let rebuildWalk: @MainActor (Loci_Trip_TripDraft) async -> Void

  init(
    client: TripTrackingClient = .live,
    cache: LocalCache = .shared,
    toasts: ActionToastCenter = .shared,
    changes: TripListChanges = .shared,
    highlights: TripEditHighlights = .shared,
    tripChanged: @escaping @MainActor () -> Void = { AskLociController.shared.tripChanged() },
    capture: @escaping @MainActor (AnalyticsEvent, [String: Any]) -> Void = { Analytics.capture($0, $1) },
    reloadActivity: @escaping @MainActor (Loci_Trip_TripDraft) async -> Void = { await TripDayActivityController.shared.reload(trip: $0) },
    rebuildWalk: @escaping @MainActor (Loci_Trip_TripDraft) async -> Void = { await StopWalk.shared.rebuild(from: $0) }
  ) {
    self.client = client
    self.cache = cache
    self.toasts = toasts
    self.changes = changes
    self.highlights = highlights
    self.tripChanged = tripChanged
    self.capture = capture
    self.reloadActivity = reloadActivity
    self.rebuildWalk = rebuildWalk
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
        toasts.show(edit.isFix ? TripEditCopy.fixUndoStale : TripEditCopy.toastStale)
      } else {
        statuses[edit.key] = .failed
      }
      return
    }
    statuses[edit.key] = .undone
    capture(.tripEditUndone, edit.analyticsCounts)
    try? await cache.put(restored, kind: .trip, id: edit.tripID)
    await reloadActivity(restored)
    await rebuildWalk(restored)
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
  private let capture: @MainActor (AnalyticsEvent, [String: Any]) -> Void
  private let celebrate: @MainActor (Loci_Trip_DayFinish, Int?) -> Void
  private let reloadActivity: @MainActor (Loci_Trip_TripDraft) async -> Void
  private let rebuildWalk: @MainActor (Loci_Trip_TripDraft) async -> Void
  /// Edit keys already announced: a replay of the same request shows nothing again.
  private var announced: Set<String> = []

  init(
    undo: TripEditUndo = .shared,
    client: TripTrackingClient = .live,
    cache: LocalCache = .shared,
    toasts: ActionToastCenter = .shared,
    changes: TripListChanges = .shared,
    highlights: TripEditHighlights = .shared,
    tripChanged: @escaping @MainActor () -> Void = { AskLociController.shared.tripChanged() },
    capture: @escaping @MainActor (AnalyticsEvent, [String: Any]) -> Void = { Analytics.capture($0, $1) },
    celebrate: @escaping @MainActor (Loci_Trip_DayFinish, Int?) -> Void = { TripEditApplier.celebrateDefault($0, day: $1) },
    reloadActivity: @escaping @MainActor (Loci_Trip_TripDraft) async -> Void = { await TripDayActivityController.shared.reload(trip: $0) },
    rebuildWalk: @escaping @MainActor (Loci_Trip_TripDraft) async -> Void = { await StopWalk.shared.rebuild(from: $0) }
  ) {
    self.celebrate = celebrate
    self.reloadActivity = reloadActivity
    self.rebuildWalk = rebuildWalk
    self.undo = undo
    self.client = client
    self.cache = cache
    self.toasts = toasts
    self.changes = changes
    self.highlights = highlights
    self.tripChanged = tripChanged
    self.capture = capture
  }

  /// The points chip, then any badge. With 0 points `show` draws no chip, but `unlocked` still shows a badge.
  static func celebrateDefault(_ finish: Loci_Trip_DayFinish, day: Int?, on feedback: PointsFeedback = .shared) {
    feedback.show(points: Int(finish.pointsAwarded), label: TripEditCopy.finishLabel(finish, day: day))
    feedback.unlocked(finish.unlocked)
  }

  /// A trip a write returned: the cache takes it unless it holds a newer copy, and only
  /// then do the Lock Screen and a running walk follow it. True when the cache took it.
  /// `tripID` is the edit's, when it has one; else the trip's own.
  @discardableResult func write(_ trip: Loci_Trip_TripDraft, tripID: String? = nil) async -> Bool {
    let id = tripID ?? trip.id
    let cached = await cache.get(Loci_Trip_TripDraft.self, kind: .trip, id: id)
    guard cached.map({ trip.version >= $0.value.version }) ?? true else { return false }
    try? await cache.put(trip, kind: .trip, id: id)
    await reloadActivity(trip)
    await rebuildWalk(trip)
    return true
  }

  func applied(_ edit: TripEditModel) async {
    guard edit.state == .applied, let trip = edit.trip else { return }
    // Ruling 3: a replay carries the trip as it is now on the server (edit.go), which a later write here may
    // still be ahead of; never overwrite a newer copy. After Undo or a hand edit its stops can differ from the card's.
    // Only a trip the cache took moves the Lock Screen and a walk: an older replay must not wind them back.
    await write(trip, tripID: edit.tripID)
    // Checked and inserted with no await between, so two overlapping calls announce once.
    guard undo.status(edit.key) == .idle, announced.insert(edit.key).inserted else { return }
    capture(.tripEditApplied, edit.analyticsCounts)
    if let finish = edit.finish, finish.dayFinished || finish.pointsAwarded > 0 || !finish.unlocked.isEmpty {
      celebrate(finish, edit.finishDayNumber)
    }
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
