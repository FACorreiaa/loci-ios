import Foundation
import LociConnectProto
import Testing

@testable import loci

/// Which side of a trip a push or a link opens on.
struct TripLinkTests {
  private static let trip = "3f0c9a1e-7b1d-4c8a-9d52-1a2b3c4d5e6f"

  /// The server's payload for a change to a trip planned together
  /// (internal/domain/push/trips.go, encoded by apns.go).
  private func push(origin: String, category: String = "loci_trip", url: String? = nil) -> [AnyHashable: Any] {
    [
      "aps": [
        "alert": ["title": "Ana suggested a change", "body": "Add Livraria Lello to day 2"],
        "sound": "default",
        "thread-id": "trip-\(Self.trip)",
        "category": category,
      ] as [String: Any],
      "sessionId": "",
      "cityName": "",
      "domain": "",
      "url": url ?? "https://lociai.fyi/trips/\(Self.trip)",
      "origin": origin,
    ]
  }

  @Test(arguments: ["trip_change", "trip_comment"])
  func aSuggestionOrACommentOpensOnOverview(_ origin: String) {
    #expect(PushRoute.tap(userInfo: push(origin: origin)) == .openLink(.trip(id: Self.trip, showsOverview: true)))
  }

  /// Overview has no chips, so a suggestion's push drops a fix.
  @Test func aTripChangePushGoesToOverviewAndDropsTheFix() {
    let fix = push(origin: "trip_change", url: "https://lociai.fyi/trips/\(Self.trip)?swap=s9&fix=closed")
    #expect(PushRoute.tap(userInfo: fix) == .openLink(.trip(id: Self.trip, swapStopID: "s9", showsOverview: true)))
  }

  @Test func aTripBriefKeepsItsFix() {
    let brief = push(origin: "trip_brief", url: "https://lociai.fyi/trips/\(Self.trip)?swap=s9&fix=closed")
    #expect(PushRoute.tap(userInfo: brief) == .openLink(.trip(id: Self.trip, swapStopID: "s9", fix: .closed)))
  }

  @Test func aTripBriefOpensAsALinkToTheTripDoes() {
    let brief = push(origin: "trip_brief", category: "loci_brief")
    #expect(PushRoute.tap(userInfo: brief) == .openLink(.trip(id: Self.trip)))
    let swap = push(origin: "trip_brief", url: "https://lociai.fyi/trips/\(Self.trip)?swap=s9")
    #expect(PushRoute.tap(userInfo: swap) == .openLink(.trip(id: Self.trip, swapStopID: "s9")))
  }

  @Test func webOwnViewParameterIsFollowed() throws {
    let overview = try #require(URL(string: "https://lociai.fyi/trips/t1?view=overview"))
    #expect(AppLink(url: overview) == .trip(id: "t1", showsOverview: true))
    let day = try #require(URL(string: "https://lociai.fyi/trips/t1?view=day"))
    #expect(AppLink(url: day) == .trip(id: "t1"))
  }
}

struct TripCopyTests {
  private func trip(_ version: Int64) -> Loci_Trip_TripDraft {
    var trip = Loci_Trip_TripDraft()
    trip.id = "t1"
    trip.version = version
    return trip
  }

  @Test func overviewNeverGoesBackToAnOlderTrip() {
    #expect(TripCopy.newer(trip(3), than: trip(4)).version == 4)
    #expect(TripCopy.newer(trip(5), than: trip(4)).version == 5)
    #expect(TripCopy.newer(trip(3), than: nil).version == 3)
    #expect(TripCopy.newest(.fresh(trip(3)), shown: trip(4)).value?.version == 4)
    let stale = TripCopy.newest(.stale(trip(3), since: .now, reason: .network("offline")), shown: trip(4))
    #expect(stale.value?.version == 4)
    #expect(stale.staleSince != nil)
  }
}
