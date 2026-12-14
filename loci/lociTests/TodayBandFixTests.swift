import Foundation
import LociConnectProto
import SwiftProtobuf
import Synchronization
import Testing

@testable import loci

@MainActor @Suite(.serialized) struct TodayBandFixTests {
  private func today(_ stops: [Loci_Trip_TripStop]) -> (Loci_Trip_TripDraft, Loci_Trip_TripDay) {
    var day = LiveDayFixtures.day("d1", stops)
    let now = Date()
    day.date = Google_Protobuf_Timestamp(date: DayTimeline.utcMidnight(ofDayContaining: now) ?? now)
    let trip = LiveDayFixtures.trip([day], version: 3)
    return (trip, trip.days[0])
  }

  private func outbox() -> StopMarkOutbox { StopMarkOutbox(defaults: UserDefaults(suiteName: "band-fix-\(UUID().uuidString)") ?? .standard) }

  @Test func aDoneOrSkippedStopIsNeverListedFirst() {
    let day = LiveDayFixtures.day(
      "d1",
      [
        LiveDayFixtures.stop("a", status: .done), LiveDayFixtures.stop("b", status: .skipped), LiveDayFixtures.stop("c", status: .open),
        LiveDayFixtures.stop("d", status: .open),
      ]
    )
    #expect(TodayBand.listed(day).map(\.id) == ["c", "d", "a"])
  }

  @MainActor @Test func theBandFlushesKeptTicksForThatTripOnly() async {
    let box = outbox()
    for trip in ["t1", "t2"] { box.put(StopMark(accountID: "u", tripID: trip, dayID: "d1", stopID: "s-\(trip)", status: .done, markedAt: Date())) }
    let marks = FakeMarks()
    let (trip, day) = today([LiveDayFixtures.stop("a", status: .open)])
    var named = trip
    named.id = "t1"
    let host = FixDayHost.outside(
      trip: { named },
      dayID: day.id,
      isOffline: { false },
      adopt: { _ in },
      outbox: box,
      marks: marks.client,
      accountID: { "u" }
    )
    await host.flush()
    #expect(await marks.sent.map(\.tripID) == ["t1"])
    #expect(host.recentReading() == nil)
  }

  @Test func withTheSwitchOffNothingIsMounted() {
    let (trip, day) = today([LiveDayFixtures.stop("a", status: .open)])
    #expect(TodayControls.fixRole(trip: trip, day: day, switchOn: false) == nil)
    #expect(TodayControls.fixRole(trip: trip, day: day, switchOn: true) == .owner)
  }

  @Test func theBandsOfflineStateReachesTheChipHost() {
    let (trip, day) = today([LiveDayFixtures.stop("a", status: .open)])
    #expect(TodayControls.fixHost(trip: trip, day: day, isOffline: true, onFixed: nil).isOffline())
    #expect(!TodayControls.fixHost(trip: trip, day: day, isOffline: false, onFixed: nil).isOffline())
  }
  /// I10: `isOffline` is the trips list's load-time value, not a live one.
  @Test func anOfflineTapEndsInTheOfflineLineAndSendsNothing() async {
    let sent = Mutex(0)
    let client = FixDayClient(
      fix: { _ throws(FixDayError) in
        sent.withLock { $0 += 1 }
        throw .other
      },
      propose: { _ throws(FixDayError) in
        sent.withLock { $0 += 1 }
        throw .other
      },
      trip: { _ throws(FixDayError) in
        sent.withLock { $0 += 1 }
        throw .other
      }
    )
    var proto = Loci_Entitlement_V1_Entitlements()
    proto.fixMyDay = true
    let answer = proto
    let cache = LocalCache(root: FileManager.default.temporaryDirectory.appending(path: "loci-band-\(UUID().uuidString)"))
    let entitlements = EntitlementsStore(cache: cache, fetch: { answer })
    await entitlements.refresh(userID: "u1")
    let (trip, day) = today([LiveDayFixtures.stop("a", status: .open)])
    let host = TodayControls.fixHost(trip: trip, day: day, isOffline: true, onFixed: nil)
    let sut = FixDayController(client: client, entitlements: entitlements, apply: { _ in }, capture: { _, _ in })
    await sut.tap(.runningLate, host: host)
    #expect(sut.phase == .said(TripEditCopy.fixOffline))
    #expect(sent.withLock { $0 } == 0)
  }

  @Test func aTickIsSentOnlyAfterPendingEditsLand() async {
    let log = Mutex<[String]>([])
    let box = outbox()
    box.put(StopMark(accountID: "u", tripID: "t1", dayID: "d1", stopID: "s", status: .done, markedAt: Date()))
    let client = StopMarkClient { _ throws(TripRPCError) in
      log.withLock { $0.append("tick") }
      return Loci_Gamification_MarkStopResponse()
    }
    var (trip, day) = today([LiveDayFixtures.stop("a", status: .open)])
    trip.id = "t1"
    let host = FixDayHost.outside(
      trip: { trip },
      dayID: day.id,
      isOffline: { false },
      adopt: { _ in },
      outbox: box,
      marks: client,
      accountID: { "u" },
      beforeFlush: { log.withLock { $0.append("edit") } }
    )
    await host.flush()
    #expect(log.withLock { $0 } == ["edit", "tick"])
  }

  @Test func theFixIsBasedOnTheVersionThePendingEditReturned() async {
    let version = Mutex<Int64>(3)
    let sentBase = Mutex<Int64?>(nil)
    let client = FixDayClient(
      fix: { request throws(FixDayError) in
        sentBase.withLock { $0 = request.baseVersion }
        throw .other
      },
      propose: { _ throws(FixDayError) in throw .other },
      trip: { _ throws(FixDayError) in throw .other }
    )
    var proto = Loci_Entitlement_V1_Entitlements()
    proto.fixMyDay = true
    let answer = proto
    let cache = LocalCache(root: FileManager.default.temporaryDirectory.appending(path: "loci-band-\(UUID().uuidString)"))
    let entitlements = EntitlementsStore(cache: cache, fetch: { answer })
    await entitlements.refresh(userID: "u1")
    let (trip, day) = today([LiveDayFixtures.stop("a", status: .open)])
    let host = TodayControls.fixHost(
      trip: trip,
      day: day,
      isOffline: false,
      onFixed: nil,
      current: {
        var live = trip
        live.version = version.withLock { $0 }
        return live
      },
      beforeFlush: { version.withLock { $0 = 4 } }
    )
    let sut = FixDayController(client: client, entitlements: entitlements, apply: { _ in }, capture: { _, _ in })
    await sut.tap(.runningLate, host: host)
    #expect(sentBase.withLock { $0 } == 4)
  }

  @Test func theFlushStopsWhenTheAccountChanges() async {
    let box = outbox()
    for stop in ["s1", "s2"] {
      box.put(StopMark(accountID: "u", tripID: "t1", dayID: "d1", stopID: stop, status: .done, markedAt: Date()))
    }
    let account = Mutex("u")
    let sent = Mutex(0)
    let client = StopMarkClient { _ throws(TripRPCError) in
      sent.withLock { $0 += 1 }
      account.withLock { $0 = "other" }
      return Loci_Gamification_MarkStopResponse()
    }
    var (trip, day) = today([LiveDayFixtures.stop("a", status: .open)])
    trip.id = "t1"
    let host = FixDayHost.outside(
      trip: { trip },
      dayID: day.id,
      isOffline: { false },
      adopt: { _ in },
      outbox: box,
      marks: client,
      accountID: { account.withLock { $0 } }
    )
    await host.flush()
    #expect(sent.withLock { $0 } == 1)
  }
}
