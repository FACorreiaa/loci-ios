import Foundation
import UserNotifications

/// Notification categories the app registers at launch. The server names one
/// in `aps.category`; a category with no actions still has to be registered for
/// iOS to treat the push as that category.
nonisolated enum NotificationCategory {
  /// A message the agent posted into a chat thread on its own (a standing task
  /// running). loci-connect-server `push.ProactiveCategory`.
  static let lociChat = "loci_chat"
  /// Friend requests and new friends (server `push.SocialCategory`).
  static let lociSocial = "loci_social"
  /// Badges and a friend passing you on the week's leaderboard (server
  /// `push.ProgressCategory`). Taps open the payload's `url`.
  static let lociProgress = "loci_progress"
  /// The local "How was it?" after a visit (RateReminder). Its buttons answer
  /// with a verdict without opening the app.
  static let lociRate = "loci_rate"
  /// The local "Were you at X?" from opt-in visit logging (VisitPrompt). Yes
  /// records the visit without opening the app.
  static let lociVisit = "loci_visit"
  /// The local "You're at X. Done?" from a walk on a trip day (WalkStopPrompt).
  /// Done ticks the stop without opening the app.
  static let lociWalkStop = "loci_walk_stop"

  /// Everything registered with `setNotificationCategories`. The search-finished
  /// push and the other local notifications carry no category and need none.
  static var all: Set<UNNotificationCategory> {
    let plain = [lociChat, lociSocial, lociProgress].map {
      UNNotificationCategory(identifier: $0, actions: [], intentIdentifiers: [], options: [])
    }
    let rate = UNNotificationCategory(
      identifier: lociRate,
      actions: RankingVerdict.allCases.map { UNNotificationAction(identifier: $0.actionIdentifier, title: $0.label) },
      intentIdentifiers: [],
      options: []
    )
    let visit = UNNotificationCategory(
      identifier: lociVisit,
      actions: [
        UNNotificationAction(identifier: VisitPrompt.yes, title: "Yes"),
        UNNotificationAction(identifier: VisitPrompt.no, title: "No", options: .destructive),
      ],
      intentIdentifiers: [],
      options: []
    )
    return Set(plain + [rate, visit, WalkStopPrompt.category])
  }
}

/// A push saying the agent posted into a thread: loci-connect-server
/// docs/push.md, "Standing tasks (proactive messages)". Routed like any other
/// session push (`SessionLink(userInfo:)`); on top of that the thread's stored
/// messages are fetched again so the new one is on the page, and the page
/// scrolls to `messageId` when the server named it.
nonisolated struct ChatPush: Sendable, Equatable {
  enum Key {
    static let aps = "aps"
    static let category = "category"
    static let messageId = "messageId"
    static let origin = "origin"
    static let sourceLabel = "sourceLabel"
  }

  var link: SessionLink
  var messageId: String?
  var sourceLabel: String?

  /// Nil for anything that is not a chat push, including the search-finished
  /// push (thread-id "search", no category) and payloads without a session.
  /// Keys this build does not know are ignored.
  init?(userInfo: [AnyHashable: Any]) {
    let aps = userInfo[Key.aps] as? [AnyHashable: Any]
    let category = aps?[Key.category] as? String
    let origin = userInfo[Key.origin] as? String
    guard category == NotificationCategory.lociChat || origin == "proactive" else { return nil }
    guard let link = SessionLink(userInfo: userInfo) else { return nil }
    self.link = link
    self.messageId = Self.nonEmpty(userInfo[Key.messageId])
    self.sourceLabel = Self.nonEmpty(userInfo[Key.sourceLabel])
  }

  init(link: SessionLink, messageId: String? = nil, sourceLabel: String? = nil) {
    self.link = link
    self.messageId = messageId
    self.sourceLabel = sourceLabel
  }

  var refresh: ThreadRefresh { ThreadRefresh(sessionId: link.sessionId, messageId: messageId) }

  private static func nonEmpty(_ value: Any?) -> String? {
    guard let string = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !string.isEmpty else { return nil }
    return string
  }
}

/// A request for the page showing `sessionId` to fetch its thread again and,
/// when `messageId` is set, bring that message into view.
nonisolated struct ThreadRefresh: Sendable, Equatable {
  var sessionId: String
  var messageId: String?
}

/// What a push does, decided from its payload and the page on screen. Pure, so
/// the rules are tested without a notification center.
nonisolated enum PushRoute: Equatable {
  /// Foreground delivery.
  enum Presentation: Equatable {
    /// Show the banner, with sound and badge.
    case banner
    /// The session is on screen: no banner.
    case suppress
    /// The session is on screen and this is a chat push: no banner, but the
    /// page fetches its thread so the message appears.
    case suppressAndRefresh(ThreadRefresh)
  }

  /// Not a session push: nothing to open. Not `none`, which reads as `Optional.none`.
  case nothing
  /// Open the session's page (the search-finished push, a deep link payload).
  case open(SessionLink)
  /// Open the session's page and show the new message on it.
  case openThread(SessionLink, ThreadRefresh)
  /// Open a page by the payload's `url` (a friend request opens Friends, an
  /// acceptance the friend's profile).
  case openLink(AppLink)

  /// A tap on the notification, cold or warm start.
  static func tap(userInfo: [AnyHashable: Any]) -> PushRoute {
    if let push = ChatPush(userInfo: userInfo) { return .openThread(push.link, push.refresh) }
    if let link = SessionLink(userInfo: userInfo) { return .open(link) }
    if let string = userInfo["url"] as? String, let url = URL(string: string), let link = AppLink(url: url) {
      return .openLink(tripLink(link, origin: userInfo[ChatPush.Key.origin] as? String))
    }
    return .nothing
  }

  /// A suggestion, an applied one or a comment on a trip planned together
  /// (server `push.BuildTripPayload`, `BuildTripCommentPayload`) is in the
  /// trip's Overview; the link is the trip's plain one, so a fix is dropped
  /// (Overview has no chips to preselect).
  private static func tripLink(_ link: AppLink, origin: String?) -> AppLink {
    guard case let .trip(id, swapStopID, _, _) = link, origin == "trip_change" || origin == "trip_comment" else { return link }
    return .trip(id: id, swapStopID: swapStopID, showsOverview: true)
  }

  /// A push arriving while the app is in front. The page for this session
  /// already on screen shows no banner (web's RunWatcher shows no toast for the
  /// run you are looking at); a chat push also refreshes that page.
  static func presentation(userInfo: [AnyHashable: Any], viewingSessionId: String?) -> Presentation {
    guard let viewingSessionId, let link = SessionLink(userInfo: userInfo), link.sessionId == viewingSessionId else { return .banner }
    if let push = ChatPush(userInfo: userInfo) { return .suppressAndRefresh(push.refresh) }
    return .suppress
  }
}
