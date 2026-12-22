import Foundation
import Observation

/// The result screens a search lands on. Raw values are the web routes
/// (loci-client/src/lib/streaming-service.ts `getDomainRoute`).
public nonisolated enum SearchDestination: String, Sendable, Equatable, CaseIterable {
  case itinerary
  case hotels
  case restaurants
  case activities

  /// Map the server's domain string (StartPayload.domain, or the `domain` query
  /// item) to a screen, exactly as web does: general and itinerary share a page.
  public init(domain: String) {
    switch domain.lowercased() {
    case "accommodation", "hotels", "domain_type_accommodation": self = .hotels
    case "dining", "restaurants", "domain_type_dining": self = .restaurants
    case "activities", "domain_type_activities": self = .activities
    default: self = .itinerary
    }
  }
}

/// A search session to open: `/itinerary?sessionId=&cityName=&domain=` and siblings.
public nonisolated struct SessionLink: Sendable, Equatable, Hashable {
  public var destination: SearchDestination
  public var sessionId: String
  public var cityName: String?
  public var domain: String?

  /// Keys shared by the deep link, the local notification's userInfo and the
  /// planned server push payload.
  public enum Key {
    public static let sessionId = "sessionId"
    public static let cityName = "cityName"
    public static let domain = "domain"
  }

  /// The `domain` of a link to a chat thread: the server sends a finished
  /// hotel comparison there (runs.ResultPath), web's `/chat?sessionId=`. It
  /// opens on the itinerary page, which reads the thread back.
  public static let chatDomain = "chat"

  public init(destination: SearchDestination, sessionId: String, cityName: String? = nil, domain: String? = nil) {
    self.destination = destination
    self.sessionId = sessionId
    self.cityName = cityName
    self.domain = domain
  }

  /// Parse `loci://itinerary?sessionId=…` (the host is the web route's first path
  /// segment). Returns nil for anything else, including `loci://oauth2redirect/…`,
  /// which belongs to ASWebAuthenticationSession.
  /// Hosts whose result links open in the app (Universal Links, `applinks:` in loci.entitlements).
  public static let webHosts: Set<String> = ["lociai.fyi", "www.lociai.fyi", "lugarly.com", "www.lugarly.com"]

  /// `loci://itinerary?sessionId=…` (notifications, OAuth-era deep links) or
  /// `https://lociai.fyi/itinerary?sessionId=…` (a shared web link). Web's
  /// `/nearme` and `/chat` have no page of their own here; their sessions open
  /// like an itinerary.
  public init?(url: URL) {
    let destination: SearchDestination?
    switch url.scheme?.lowercased() {
    case "loci":
      destination = url.host().flatMap(SearchDestination.init(rawValue:))
    case "https":
      guard let host = url.host()?.lowercased(), Self.webHosts.contains(host) else { return nil }
      let route = url.pathComponents.dropFirst().first ?? ""
      destination = route == "nearme" || route == Self.chatDomain ? .itinerary : SearchDestination(rawValue: route)
    default:
      destination = nil
    }
    guard let destination else { return nil }
    let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
    func value(_ name: String) -> String? { items.first { $0.name == name }?.value.flatMap { $0.isEmpty ? nil : $0 } }
    guard let sessionId = value(Key.sessionId) else { return nil }
    self.init(destination: destination, sessionId: sessionId, cityName: value(Key.cityName), domain: value(Key.domain))
  }

  /// Parse a notification's userInfo.
  public init?(userInfo: [AnyHashable: Any]) {
    guard let sessionId = userInfo[Key.sessionId] as? String, !sessionId.isEmpty else { return nil }
    let domain = userInfo[Key.domain] as? String
    self.init(
      destination: SearchDestination(domain: domain ?? ""),
      sessionId: sessionId,
      cityName: (userInfo[Key.cityName] as? String).flatMap { $0.isEmpty ? nil : $0 },
      domain: domain
    )
  }

  public var url: URL? {
    var components = URLComponents()
    components.scheme = "loci"
    components.host = destination.rawValue
    components.queryItems = [URLQueryItem(name: Key.sessionId, value: sessionId)]
    if let cityName { components.queryItems?.append(URLQueryItem(name: Key.cityName, value: cityName)) }
    if let domain { components.queryItems?.append(URLQueryItem(name: Key.domain, value: domain)) }
    return components.url
  }

  public var userInfo: [String: String] {
    var info = [Key.sessionId: sessionId]
    if let cityName { info[Key.cityName] = cityName }
    info[Key.domain] = domain ?? destination.rawValue
    return info
  }
}

/// Why a trip brief offers to fix today: the only two values the server sends
/// (`tripbrief/build.go`). Any other `?fix=` value is no fix.
public nonisolated enum FixLinkReason: String, Sendable, Hashable {
  case rain
  case closed
}

/// A signed-in page to open from a link: web's `/lists/:id`, `/packs/:slug`,
/// `/trips/:id`, `/recents`, `/contribute`, and the social pages — `/t/:code`
/// (a shared trip), `/invite/:code`, `/u/:username`, `/friends` and
/// `/friends/trips/:id`. Parsed after `SessionLink`, so a
/// result link keeps its meaning. The AASA entries for the https form ship
/// with the web side (plan Phase 8); until then only `loci://` reaches the app.
public nonisolated enum AppLink: Sendable, Equatable, Hashable {
  case list(id: String)
  case pack(slug: String)
  /// `/trips/<id>`; `?swap=<stop>` (a trip brief that saw a closed stop) opens
  /// the swap picker on that stop. `?view=overview`, web's own, opens on
  /// Overview rather than the day. `?fix=rain|closed` opens today with that Fix
  /// my day chip chosen; a link never sends a fix.
  case trip(id: String, swapStopID: String? = nil, showsOverview: Bool = false, fix: FixLinkReason? = nil)
  /// A trip on one of its days, for a walk brought back (`WalkResume`). The app's own: no URL is one.
  case tripDay(id: String, dayID: String)
  case recents
  case contribute
  case sharedTrip(code: String)
  case invite(code: String)
  /// `/j/<code>`: an invite onto someone's trip, as a co-planner.
  case tripInvite(code: String)
  case user(username: String)
  case friends
  /// `/friends?tab=requests`: where a follow-request push opens.
  case followRequests
  case friendTrip(id: String)
  /// `/friends?tab=leaderboard` and `?tab=progress`: where a progress push
  /// (a badge, a friend passing you) opens.
  case leaderboard
  case progress
  /// `/achievements`: where an achievement push opens.
  case achievements
  /// Email links, allowed signed out: `/auth/reset-password?token=…`, `/auth/confirm-email-change?token=…`.
  case resetPassword(token: String)
  case confirmEmail(token: String)
  /// `lociai.fyi/share/<code>` or the API host's own `api.lociai.fyi/share/<code>`.
  case shared(code: String)
  /// `/recap/trip/<id>`: a finished trip's recap, where its push opens.
  case tripRecap(tripID: String)
  /// `/recap/year/<year>`: the year in review, where its push opens.
  case yearRecap(year: Int)
  /// `/r/<code>`: someone's shared recap.
  case sharedRecap(code: String)
  /// `loci://plan?q=…` (Siri, Shortcuts): Discover's composer, filled in.
  case plan(prompt: String)
  /// `loci://nearby`: Near me.
  case nearby

  /// `loci://lists/abc` (the host is the route, as in `SessionLink`) or
  /// `https://lociai.fyi/lists/abc`. Anything with a missing id or extra
  /// segments is nil, so the link stays in Safari.
  /// `/friends`, or its `?tab=leaderboard` / `?tab=progress` / `?tab=requests` pages.
  private static func friendsTab(_ url: URL) -> AppLink {
    switch URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "tab" })?.value {
    case "leaderboard": .leaderboard
    case "progress": .progress
    case "requests": .followRequests
    default: .friends
    }
  }

  /// A query item's value; nil when it is missing or empty.
  private static func query(_ name: String, in url: URL) -> String? {
    let value = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == name }?.value
    return value?.isEmpty == false ? value : nil
  }

  public init?(url: URL) {
    var segments: [String]
    switch url.scheme?.lowercased() {
    case "loci":
      guard let host = url.host(), !host.isEmpty else { return nil }
      segments = [host] + url.pathComponents.dropFirst()
    case "https":
      guard let web = Self.webSegments(of: url) else { return nil }
      segments = web
    default:
      return nil
    }
    segments.removeAll { $0.isEmpty }
    if let link = Self.appOnlyLink(segments, url: url) ?? Self.recapLink(segments) ?? Self.socialLink(segments, url: url) {
      self = link
      return
    }
    switch (segments.first?.lowercased(), segments.count) {
    case ("lists", 2): self = .list(id: segments[1])
    case ("packs", 2): self = .pack(slug: segments[1])
    case ("trips", 2):
      let showsOverview = Self.query("view", in: url) == "overview"
      let fix = Self.query("fix", in: url).flatMap(FixLinkReason.init(rawValue:))
      self = .trip(id: segments[1], swapStopID: Self.query("swap", in: url), showsOverview: showsOverview, fix: fix)
    case ("recents", 1): self = .recents
    case ("contribute", 1): self = .contribute
    case ("t", 2): self = .sharedTrip(code: segments[1])
    case ("invite", 2): self = .invite(code: segments[1])
    case ("j", 2): self = .tripInvite(code: segments[1])
    case ("auth", 2):
      guard let link = Self.authLink(page: segments[1], url: url) else { return nil }
      self = link
    case ("share", 2): self = .shared(code: segments[1])
    default: return nil
    }
  }
}

nonisolated extension AppLink {
  /// Opens without a session: the email links. Everything else needs the tabs.
  public var isAuthEdge: Bool {
    switch self {
    case .resetPassword, .confirmEmail: true
    default: false
    }
  }

  /// Path segments of a web link this app owns: the web hosts, or the API
  /// host only for `/share/<code>` (share links are minted there today).
  static func webSegments(of url: URL) -> [String]? {
    guard let host = url.host()?.lowercased() else { return nil }
    let segments = Array(url.pathComponents.dropFirst())
    if SessionLink.webHosts.contains(host) { return segments }
    guard ShareLinks.apiHosts.contains(host), segments.first?.lowercased() == "share" else { return nil }
    return segments
  }

  /// Links only the app answers, from its intents; the web has no such page.
  static func appOnlyLink(_ segments: [String], url: URL) -> AppLink? {
    guard url.scheme?.lowercased() == "loci" else { return nil }
    switch (segments.first?.lowercased(), segments.count) {
    case ("plan", 1):
      let prompt = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "q" }?.value?
        .trimmingCharacters(in: .whitespacesAndNewlines)
      return .plan(prompt: prompt ?? "")
    case ("nearby", 1): return .nearby
    default: return nil
    }
  }

  /// `/u/<username>`, `/friends` (and its tabs), `/friends/trips/<id>`, `/achievements`, and `/profile`
  /// (a cheer on a city or trip opens it; the app's nearest page is Your progress). Nil for anything else.
  static func socialLink(_ segments: [String], url: URL) -> AppLink? {
    switch (segments.first?.lowercased(), segments.count) {
    case ("u", 2): .user(username: segments[1])
    case ("friends", 1): friendsTab(url)
    case ("friends", 3) where segments[1].lowercased() == "trips": .friendTrip(id: segments[2])
    case ("achievements", 1): .achievements
    case ("profile", 1): .progress
    default: nil
    }
  }

  /// `/recap/trip/<id>`, `/recap/year/<year>` and `/r/<code>`; nil for anything else.
  static func recapLink(_ segments: [String]) -> AppLink? {
    switch (segments.first?.lowercased(), segments.count) {
    case ("r", 2): .sharedRecap(code: segments[1])
    case ("recap", 3) where segments[1].lowercased() == "trip": .tripRecap(tripID: segments[2])
    case ("recap", 3) where segments[1].lowercased() == "year": recapYear(segments[2]).map { .yearRecap(year: $0) }
    default: nil
    }
  }

  /// A four-digit year the server accepts (2024–2100), else nil.
  static func recapYear(_ text: String) -> Int? {
    guard text.count == 4, text.allSatisfy(\.isASCII), let year = Int(text), (2024...2100).contains(year) else { return nil }
    return year
  }

  /// `/auth/reset-password?token=…` and `/auth/confirm-email-change?token=…`; no token, no page.
  static func authLink(page: String, url: URL) -> AppLink? {
    guard let token = token(in: url), !token.isEmpty else { return nil }
    switch page.lowercased() {
    case "reset-password": return .resetPassword(token: token)
    case "confirm-email-change": return .confirmEmail(token: token)
    default: return nil
    }
  }

  static func token(in url: URL) -> String? {
    URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "token" }?.value?
      .trimmingCharacters(in: .whitespacesAndNewlines)
  }
}

/// App-wide navigation requests that arrive from outside a view: deep links and
/// notification taps. Views observe `pendingSession` and clear it once shown.
@MainActor @Observable public final class AppRouter {
  public static let shared = AppRouter()

  public enum Tab: Hashable { case discover, calendar, assistant, saved, profile }

  public var selectedTab: Tab = .discover
  public var pendingSession: SessionLink?
  /// A page from an `AppLink`, taken by the tab `tab(for:)` names (`takeLink`).
  public var pendingLink: AppLink?
  /// A thread to fetch again, set by a chat push. The page showing that session
  /// takes it (`takeThreadRefresh`), whether it was already open or opens now.
  var threadRefresh: ThreadRefresh?
  /// Bumped by "New chat" on a results page: Ask Loci pops to its root and
  /// puts the cursor in its composer, whichever tab the page was on.
  public private(set) var newChatRequest = 0

  /// Returns true when the URL was a Loci route; false lets other handlers see it.
  @discardableResult public func open(_ url: URL) -> Bool {
    if let link = SessionLink(url: url) {
      open(link)
      return true
    }
    guard let link = AppLink(url: url) else { return false }
    open(link)
    return true
  }

  public func open(_ link: AppLink) {
    // Kept for the sign-up that may follow, which records who invited it.
    if case let .invite(code) = link { PendingInvite.remember(code) }
    selectedTab = Self.tab(for: link)
    pendingLink = link
  }

  /// The tab that owns a page. Trips hang off Calendar; the You hub is Profile,
  /// which also holds Friends and everything reached from it.
  static func tab(for link: AppLink) -> Tab {
    switch link {
    case .list: .saved
    case .pack, .shared, .sharedRecap, .plan, .nearby: .discover
    case .trip, .tripDay, .tripRecap, .tripInvite: .calendar
    case .recents, .contribute, .sharedTrip, .invite, .user, .friends, .followRequests, .friendTrip, .leaderboard, .progress, .achievements,
      .resetPassword, .confirmEmail, .yearRecap:
      .profile
    }
  }

  /// The pending link when `tab` owns it, cleared so it opens once.
  func takeLink(for tab: Tab) -> AppLink? {
    guard let link = pendingLink, Self.tab(for: link) == tab else { return nil }
    pendingLink = nil
    return link
  }

  public func startNewChat() {
    selectedTab = .assistant
    newChatRequest += 1
  }

  public func open(_ link: SessionLink) {
    selectedTab = .assistant
    pendingSession = link
  }

  /// Open a session and show a message the agent just posted in it.
  func open(_ link: SessionLink, refresh: ThreadRefresh) {
    threadRefresh = refresh
    open(link)
  }

  /// Ask the page showing `refresh.sessionId` to fetch its thread again.
  func refreshThread(_ refresh: ThreadRefresh) {
    threadRefresh = refresh
  }

  /// The pending refresh for `sessionId`, cleared so it runs once.
  func takeThreadRefresh(for sessionId: String) -> ThreadRefresh? {
    guard let refresh = threadRefresh, refresh.sessionId == sessionId else { return nil }
    threadRefresh = nil
    return refresh
  }
}
