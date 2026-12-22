import Foundation

/// A walk on a trip day, kept on the phone while it runs, so a walk the
/// system or a swipe killed comes back when Loci opens again. Only where it
/// is: which stops are done comes back from the server.
nonisolated struct WalkSession: Codable, Equatable, Sendable {
  var accountID: String
  var tripID: String
  var dayID: String
  var startedAt: Date
  /// The last sign of the walk running: its start, then location fixes.
  var touchedAt: Date
}

nonisolated struct WalkSessionStore: @unchecked Sendable {
  static let key = "loci_walk_session"
  /// A walk left this long is over. Bringing it back would turn GPS on for
  /// someone who has long stopped walking.
  static let keep: TimeInterval = 3 * 3600
  /// Fixes come every second or so; the walk is written down once a minute.
  static let touchEvery: TimeInterval = 60

  var defaults: UserDefaults = .standard

  func save(_ session: WalkSession) {
    if let data = try? JSONEncoder().encode(session) { defaults.set(data, forKey: Self.key) }
  }

  func clear() { defaults.removeObject(forKey: Self.key) }

  /// The walk is still going: written down at most once a minute.
  func touch(now: Date = Date()) {
    guard var session = stored(), now.timeIntervalSince(session.touchedAt) >= Self.touchEvery else { return }
    session.touchedAt = now
    save(session)
  }

  /// The walk to bring back for this account, if one was cut off lately and
  /// on this same day. Another account's, or an old one, is dropped.
  func fresh(accountID: String, now: Date = Date(), calendar: Calendar = .current) -> WalkSession? {
    // No account yet (still loading, or a locked phone): nothing is decided.
    guard let session = stored(), !accountID.isEmpty else { return nil }
    let isFresh =
      session.accountID == accountID
      && now.timeIntervalSince(session.touchedAt) < Self.keep
      && calendar.isDate(session.touchedAt, inSameDayAs: now)
    guard isFresh else {
      clear()
      return nil
    }
    return session
  }

  func stored() -> WalkSession? {
    defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(WalkSession.self, from: $0) }
  }
}

/// Brings back a walk the app lost when it was killed: the first time Loci
/// comes to the front, a walk cut off lately reopens its trip, whose day
/// screen starts it again (`LiveDayView`). Once per launch, so a walk the
/// traveller then leaves stays left.
enum WalkResume {
  private static var hasLooked = false

  static func onActive(
    walk: StopWalk = .shared,
    sessions: WalkSessionStore = WalkSessionStore(),
    accountID: String = AuthSessionManager.shared.currentUserID ?? ""
  ) {
    guard !hasLooked, !accountID.isEmpty else { return }
    hasLooked = true
    guard walk.phase == .idle, let session = sessions.fresh(accountID: accountID) else { return }
    AppRouter.shared.open(route(for: session))
  }

  /// The trip, on the walk's day: the Day tab is what starts a day walk again, and a walk from
  /// Overview may be on a trip that opens there. One over what is left is on no day of the trip,
  /// and comes back wherever the trip opens (`TripScreenModel`).
  nonisolated static func route(for session: WalkSession) -> AppLink {
    guard Leftovers.cityKey(fromDayID: session.dayID) == nil else { return .trip(id: session.tripID) }
    return .tripDay(id: session.tripID, dayID: session.dayID)
  }

  /// The day of this trip whose walk was cut off, if the walk is not running.
  static func day(
    toResumeIn tripID: String,
    walk: StopWalk = .shared,
    sessions: WalkSessionStore = WalkSessionStore(),
    accountID: String = AuthSessionManager.shared.currentUserID ?? ""
  ) -> String? {
    guard walk.phase == .idle, let session = sessions.fresh(accountID: accountID), session.tripID == tripID else { return nil }
    return session.dayID
  }

  /// The city key of this trip's walk that was cut off, when it was over what is left ("Pick up
  /// where you left off"). Nil for a walk on a day.
  static func leftCity(
    toResumeIn tripID: String,
    walk: StopWalk = .shared,
    sessions: WalkSessionStore = WalkSessionStore(),
    accountID: String = AuthSessionManager.shared.currentUserID ?? ""
  ) -> String? {
    day(toResumeIn: tripID, walk: walk, sessions: sessions, accountID: accountID).flatMap(Leftovers.cityKey(fromDayID:))
  }
}
