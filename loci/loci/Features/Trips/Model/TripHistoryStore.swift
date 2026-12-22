import Foundation
import LociConnectProto
import Observation

/// A trip's saved versions, newest first, and restoring one of them.
@MainActor @Observable
final class TripHistoryStore {
  private(set) var rows: [Loci_Trip_TripVersion] = []
  private(set) var isLoading = false
  /// True once a load finished, so the empty state never shows before it.
  private(set) var hasLoaded = false
  /// Set only by a conflict: the version the reload found, for the retry.
  private var retryBase: Int64?
  /// A version conflict: said once, after the list was reloaded.
  private(set) var notice: String?
  /// Any other failure the person can act on.
  private(set) var error: String?

  private let tripID: String
  private let client: TripTrackingClient
  /// Bumped by every load so a slower, older one never overwrites a newer one.
  private var generation = 0

  init(tripID: String, client: TripTrackingClient) {
    self.tripID = tripID
    self.client = client
  }

  func clearNotice() { notice = nil }
  func clearError() { error = nil }

  func load() async {
    generation += 1
    let mine = generation
    isLoading = true
    defer { if mine == generation { isLoading = false } }
    do {
      let loaded = try await client.versions(tripID)
      guard !Task.isCancelled, mine == generation else { return }
      rows = loaded
      hasLoaded = true
    } catch {
      guard !Task.isCancelled, mine == generation, !error.isCancelled else { return }
      self.error = error.message
      hasLoaded = true
    }
  }

  /// Restores `version` against `baseVersion`. A conflict reloads the list and
  /// asks for another try; the restored trip is returned for the editor.
  func restore(version: Int64, baseVersion: Int64) async -> Loci_Trip_TripDraft? {
    do {
      return try await client.restoreVersion(tripID, version, baseVersion)
    } catch {
      if error.isCancelled { return nil }
      if error.isVersionConflict {
        await load()
        retryBase = rows.map(\.version).max()
        notice = "This trip changed. Try again."
      } else {
        self.error = error.message
      }
      return nil
    }
  }

  /// What a restore is checked against: the editor's version, so another
  /// device's edit still conflicts. Only a retry after a conflict uses the
  /// version that reload found.
  func baseVersion(editor: Int64) -> Int64 { retryBase ?? editor }

  /// The newest version the history knows, never older than the editor's.
  func headVersion(fallback: Int64) -> Int64 {
    max(fallback, rows.map(\.version).max() ?? fallback)
  }

  func canRestore(_ row: Loci_Trip_TripVersion, currentVersion: Int64) -> Bool {
    row.version != currentVersion
  }

  static func title(_ row: Loci_Trip_TripVersion) -> String {
    let summary = row.summary.trimmingCharacters(in: .whitespacesAndNewlines)
    return summary.isEmpty ? "Version \(row.version)" : summary
  }

  static func sourceLabel(_ source: String) -> String {
    switch source {
    case "editor": "Edited"
    case "note": "Note"
    case "rename": "Renamed"
    case "restore": "Restored"
    case "chat": "Lugarly"
    default: "Saved"
    }
  }
}
