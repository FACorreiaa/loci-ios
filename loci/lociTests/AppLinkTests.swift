import Foundation
import LociConnectProto
import Testing

@testable import loci

struct AppLinkTests {
  private func url(_ string: String) throws -> URL { try #require(URL(string: string)) }

  @Test func fixLinksParse() throws {
    #expect(AppLink(url: try url("loci://trips/t1?fix=rain")) == .trip(id: "t1", fix: .rain))
    #expect(AppLink(url: try url("https://lociai.fyi/trips/t1?swap=s1&fix=closed")) == .trip(id: "t1", swapStopID: "s1", fix: .closed))
    #expect(AppLink(url: try url("loci://trips/t1?fix=flood")) == .trip(id: "t1"))
  }

  @Test func aFixLinkMakesItsPreselect() {
    #expect(FixPreselect(link: .rain, swapStopID: "s1") == FixPreselect(reason: .raining, stopID: nil))
    #expect(FixPreselect(link: .closed, swapStopID: "s1") == FixPreselect(reason: .closed, stopID: "s1"))
    #expect(FixPreselect(link: nil, swapStopID: "s1") == nil)
  }

  @Test(arguments: [
    ("loci://lists/l1", AppLink.list(id: "l1")),
    ("loci://packs/lisbon-3-days", .pack(slug: "lisbon-3-days")),
    ("loci://trips/t1", .trip(id: "t1")),
    ("loci://recents", .recents),
    ("loci://contribute", .contribute),
    ("https://lociai.fyi/lists/l1", .list(id: "l1")),
    ("https://www.lociai.fyi/packs/lisbon-3-days", .pack(slug: "lisbon-3-days")),
    ("https://lociai.fyi/trips/t1?tab=days", .trip(id: "t1")),
    ("https://lociai.fyi/trips/t1?swap=s9", .trip(id: "t1", swapStopID: "s9")),
    ("https://lociai.fyi/trips/t1?swap=", .trip(id: "t1")),
    ("https://lociai.fyi/recents", .recents),
    ("https://LOCIAI.FYI/contribute/", .contribute),
    ("https://lociai.fyi/t/abc123", .sharedTrip(code: "abc123")),
    ("https://lociai.fyi/invite/inv1", .invite(code: "inv1")),
    ("https://lociai.fyi/j/tripinv1", .tripInvite(code: "tripinv1")),
    ("https://lociai.fyi/u/ana", .user(username: "ana")),
    ("https://lociai.fyi/friends", .friends),
    ("https://lociai.fyi/friends?tab=add", .friends),
    ("https://lociai.fyi/friends/trips/t2", .friendTrip(id: "t2")),
    ("https://lociai.fyi/friends?tab=requests", .followRequests),
    ("https://lociai.fyi/achievements", .achievements),
    ("loci://achievements", .achievements),
    ("https://lociai.fyi/profile", .progress),
    ("loci://u/ana", .user(username: "ana")),
    ("https://lociai.fyi/share/abc", .shared(code: "abc")),
    ("https://api.lociai.fyi/share/abc", .shared(code: "abc")),
    ("https://api.lugarly.com/share/abc", .shared(code: "abc")),
    ("https://lugarly.com/trips/t1", .trip(id: "t1")),
    ("https://www.lugarly.com/j/tripinv1", .tripInvite(code: "tripinv1")),
    ("loci://share/abc", .shared(code: "abc")),
    ("https://lociai.fyi/recap/trip/t9", .tripRecap(tripID: "t9")),
    ("loci://recap/trip/t9", .tripRecap(tripID: "t9")),
    ("https://lociai.fyi/r/MpadNH462QzV", .sharedRecap(code: "MpadNH462QzV")),
    ("https://lociai.fyi/recap/year/2026", .yearRecap(year: 2026)),
    ("loci://recap/year/2026", .yearRecap(year: 2026)),
  ])
  func parsesEveryRoute(_ string: String, _ expected: AppLink) throws {
    #expect(AppLink(url: try #require(URL(string: string))) == expected)
  }

  @Test(arguments: [
    "loci://lists",
    "loci://lists/",
    "loci://trips/t1/edit",
    "https://lociai.fyi/recap/year/abc",
    "https://lociai.fyi/recap/year/1999",
    "https://lociai.fyi/recap/year/20261",
    "https://lociai.fyi/recap/year",
    "https://lociai.fyi/recap/trip",
    "https://lociai.fyi/r",
    "loci://recents/extra",
    "loci://oauth2redirect/google?code=x",
    "loci://itinerary?sessionId=abc",
    "https://example.com/lists/l1",
    "https://lociai.fyi/lists",
    "https://lociai.fyi/packs/a/b",
    "https://lociai.fyi/pricing",
    "http://lociai.fyi/lists/l1",
    "https://lociai.fyi/t",
    "https://lociai.fyi/u/ana/trips",
    "https://lociai.fyi/friends/feed/t2",
    "mailto:hi@lociai.fyi",
  ])
  func rejectsIncompleteAndForeignLinks(_ string: String) throws {
    #expect(AppLink(url: try #require(URL(string: string))) == nil)
  }

  /// A result link must keep opening the session, not fall through to AppLink.
  @Test func sessionLinksAreNotAppLinks() throws {
    let url = try #require(URL(string: "https://lociai.fyi/itinerary?sessionId=abc"))
    #expect(SessionLink(url: url) != nil)
    #expect(AppLink(url: url) == nil)
  }

  @MainActor @Test(arguments: [
    (AppLink.list(id: "l1"), AppRouter.Tab.saved),
    (.pack(slug: "p"), .discover),
    (.trip(id: "t1"), .calendar),
    (.tripDay(id: "t1", dayID: "d2"), .calendar),
    (.recents, .profile),
    (.contribute, .profile),
    (.sharedTrip(code: "c"), .profile),
    (.invite(code: "c"), .profile),
    (.tripInvite(code: "c"), .calendar),
    (.user(username: "ana"), .profile),
    (.friends, .profile),
    (.friendTrip(id: "t2"), .profile),
    (.followRequests, .profile),
    (.achievements, .profile),
    (.resetPassword(token: "t"), .profile),
    (.confirmEmail(token: "t"), .profile),
    (.shared(code: "abc"), .discover),
  ])
  func routesToTheOwningTab(_ link: AppLink, _ tab: AppRouter.Tab) {
    let router = AppRouter()
    router.open(link)
    #expect(router.selectedTab == tab)
    #expect(router.takeLink(for: tab == .saved ? .profile : .saved) == nil)
    #expect(router.takeLink(for: tab) == link)
    #expect(router.pendingLink == nil)
  }

  @MainActor @Test func openURLPrefersSessionLinks() throws {
    let router = AppRouter()
    #expect(router.open(try #require(URL(string: "loci://hotels?sessionId=s1"))))
    #expect(router.selectedTab == .assistant)
    #expect(router.pendingSession?.sessionId == "s1")
    #expect(router.pendingLink == nil)

    #expect(router.open(try #require(URL(string: "https://lociai.fyi/trips/t9"))))
    #expect(router.selectedTab == .calendar)
    #expect(router.pendingLink == .trip(id: "t9"))

    #expect(!router.open(try #require(URL(string: "https://lociai.fyi/pricing"))))
  }
}
