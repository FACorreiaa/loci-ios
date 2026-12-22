import CoreLocation
import Foundation
import UserNotifications

/// "You're at X. Done?" on the Lock Screen, from a walk on a trip day. Done
/// ticks the stop without opening Loci; a tap opens the trip.
///
/// The app may have been killed since it asked, so the notification carries
/// everything the tick needs. When the walk that asked is still running, the
/// tick goes through it (and the day screen), so both move on; otherwise it
/// is kept in the outbox and sent from here, and the day screen picks it up
/// when it next opens.
@MainActor enum WalkStopPrompt {
  nonisolated static let done = "walk_stop_done"

  nonisolated enum Key {
    static let tripID = "tripId"
    static let dayID = "dayId"
    static let stopID = "stopId"
    static let accountID = "accountId"
    static let latitude = "lat"
    static let longitude = "lon"
    static let accuracy = "acc"
    static let observedAt = "at"
  }

  nonisolated static var category: UNNotificationCategory {
    UNNotificationCategory(
      identifier: NotificationCategory.lociWalkStop,
      actions: [UNNotificationAction(identifier: done, title: String(localized: "Done"))],
      intentIdentifiers: [],
      options: []
    )
  }

  /// The arrival fix rides along: a tick sent late still says when and where
  /// the traveller was.
  static func userInfo(ticks: WalkTicks, stopID: String, fix: StopMark.Fix?) -> [String: Any] {
    var info: [String: Any] = [
      Key.tripID: ticks.tripID,
      Key.dayID: ticks.dayOf?(stopID) ?? ticks.dayID,
      Key.stopID: stopID,
      Key.accountID: ticks.accountID,
    ]
    if let fix {
      info[Key.latitude] = fix.latitude
      info[Key.longitude] = fix.longitude
      info[Key.accuracy] = fix.accuracy
      info[Key.observedAt] = fix.observedAt.timeIntervalSince1970
    }
    return info
  }

  /// The tick a Done stands for, or nil when the notification lacks a part. Nil too for the
  /// leftovers walk's own day, which the server does not know.
  nonisolated static func mark(from info: [AnyHashable: Any], now: Date = Date()) -> StopMark? {
    guard let tripID = info[Key.tripID] as? String, let dayID = info[Key.dayID] as? String,
      let stopID = info[Key.stopID] as? String, let accountID = info[Key.accountID] as? String,
      ![tripID, dayID, stopID, accountID].contains(where: \.isEmpty),
      !dayID.hasPrefix(Leftovers.dayPrefix)
    else { return nil }
    return StopMark(
      accountID: accountID,
      tripID: tripID,
      dayID: dayID,
      stopID: stopID,
      status: .done,
      markedAt: now,
      fix: fix(from: info),
      visit: nil
    )
  }

  nonisolated static func fix(from info: [AnyHashable: Any]) -> StopMark.Fix? {
    guard let latitude = info[Key.latitude] as? Double, let longitude = info[Key.longitude] as? Double,
      let accuracy = info[Key.accuracy] as? Double, let at = info[Key.observedAt] as? Double
    else { return nil }
    let location = CLLocation(
      coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: longitude),
      altitude: 0,
      horizontalAccuracy: accuracy,
      verticalAccuracy: -1,
      timestamp: Date(timeIntervalSince1970: at)
    )
    return StopMark.Fix(location)
  }

  /// Done ticks the stop, for the account that walked it and no other: kept,
  /// and sent now when that account is signed in. A tap
  /// opens the trip. Returns once the tick is sent or kept, because an app
  /// woken for this may be suspended straight after.
  static func handle(
    actionIdentifier: String,
    userInfo: [AnyHashable: Any],
    walk: StopWalk = .shared,
    currentAccount: String = AuthSessionManager.shared.currentUserID ?? "",
    outbox: StopMarkOutbox = StopMarkOutbox(),
    client: StopMarkClient = .live
  ) async {
    guard let mark = mark(from: userInfo) else { return }
    switch actionIdentifier {
    case done:
      if await walk.markDone(stopID: mark.stopID, tripID: mark.tripID) { return }
      // Kept first: a locked phone may not read the account yet, and the
      // outbox only ever sends a tick for the account that made it.
      outbox.put(mark)
      guard mark.accountID == currentAccount else { return }
      _ = await outbox.flush(accountID: mark.accountID, tripID: mark.tripID, using: client)
    case UNNotificationDefaultActionIdentifier:
      AppRouter.shared.open(.trip(id: mark.tripID))
    default:
      break
    }
  }
}
