import Foundation
import LociConnectProto
import Observation

/// The signed-in account's plan, refreshed on sign-in and after a free-limit
/// refusal, with the last known copy shown on a cold launch (`cacheThrough`).
/// Nothing reads it to gate a feature while `PlanGating.enabled` is false;
/// the You hub shows it, and the results pages use the same plan names.
@MainActor @Observable final class EntitlementsStore {
  static let shared = EntitlementsStore()

  private(set) var current: Entitlements = .free
  /// How `current` was obtained; nil until the first refresh for a user.
  private(set) var loaded: Loaded<Loci_Entitlement_V1_Entitlements>?
  private(set) var userID: String?
  /// True once this user's plan is known, from the phone's copy or the server.
  private(set) var hasAnswer = false
  /// Set when a fix came back Unimplemented: the server no longer offers it
  /// whatever the cached copy says. Only a fresh answer, a sign-out or an
  /// account switch lifts it.
  private var held = false
  /// The same for trip progress, so one feature's refusal never switches the other off.
  private var progressHeld = false
  private var lastAttempt: Date?

  static let minRefreshInterval: TimeInterval = 300

  /// Fix my day is on only while the server says so and no refusal holds it off.
  var fixMyDay: Bool { current.fixMyDay && !held }
  /// Trip progress is on only while the server says so and no refusal holds it off.
  var tripProgress: Bool { current.tripProgress && !progressHeld }

  private let cache: LocalCache
  private let fetch: @Sendable () async throws -> Loci_Entitlement_V1_Entitlements
  private let now: () -> Date

  init(
    cache: LocalCache = .shared,
    fetch: @escaping @Sendable () async throws -> Loci_Entitlement_V1_Entitlements = EntitlementsAPI.fetchProto,
    now: @escaping () -> Date = Date.init
  ) {
    self.cache = cache
    self.fetch = fetch
    self.now = now
  }

  /// A fix answered Unimplemented: switch it off until the next fresh answer.
  func noteFixMyDayUnavailable() {
    held = true
  }

  /// A trip-progress call answered Unimplemented: switch it off until the next fresh answer.
  func noteTripProgressUnavailable() {
    progressHeld = true
  }

  /// Restore and foreground: at most one refresh per `minRefreshInterval` per user.
  func refreshIfStale(userID: String?) async {
    guard let userID, !userID.isEmpty else { return }
    if self.userID == userID, let lastAttempt, now().timeIntervalSince(lastAttempt) < Self.minRefreshInterval { return }
    lastAttempt = now()
    await refresh(userID: userID)
  }

  /// Copy first, then the server. Without a user there is nothing to ask for.
  func refresh(userID: String?) async {
    guard let userID, !userID.isEmpty else {
      reset()
      return
    }
    if self.userID != userID {
      self.userID = userID
      current = .free
      loaded = nil
      held = false
      progressHeld = false
      hasAnswer = false
    }
    let fetch = fetch
    let result = await cacheThrough(
      Loci_Entitlement_V1_Entitlements.self,
      kind: .entitlements,
      id: userID,
      cache: cache,
      onCached: { [weak self] copy in
        // A sign-out or account switch while this was loading wins.
        guard let self, self.userID == userID else { return }
        self.current = Entitlements(copy.value)
        self.hasAnswer = true
      }
    ) { try await fetch() }
    guard self.userID == userID else { return }
    loaded = result
    if case .fresh = result {
      held = false
      progressHeld = false
    }
    if let value = result.value {
      current = Entitlements(value)
      hasAnswer = true
    }
  }

  /// After a free-limit refusal the counters are stale: ask again.
  func invalidate() async {
    await refresh(userID: userID ?? AuthSessionManager.shared.currentUserID)
  }

  /// Sign-out: back to the free shape, no user.
  func reset() {
    userID = nil
    current = .free
    loaded = nil
    held = false
    progressHeld = false
    hasAnswer = false
    lastAttempt = nil
  }
}
