import Connect
import Foundation
import LociConnectProto
import SwiftProtobuf
import Testing

@testable import loci

/// A walk hands the store a trip an edit, a fix or an Undo wrote (`adoptEdited`).
/// Its own file: `LiveDayStoreTests.swift` is at the length cap.
@MainActor @Suite(.serialized) struct LiveDayStoreEditedTests {
  /// Final review 10: a kept tick older than the stop's status on the edited trip gives way, as after `reload`.
  @Test func anEditedTripDropsAKeptTickItIsNewerThan() async {
    let suite = UserDefaults(suiteName: "live-day-edited-\(UUID().uuidString)") ?? .standard
    let trip = LiveDayFixtures.trip(stops: ["a", "b", "c"])
    let marks = FakeMarks()
    let clock = FakeClock()
    let outbox = StopMarkOutbox(defaults: suite)
    let store = LiveDayStore(
      trip: trip,
      dayID: "d1",
      client: FakeTripServer(trip).client,
      marks: marks.client,
      cache: RouteLegCache(directions: FakeDirections().closure, pacing: .init(limit: 10_000)),
      preferences: OriginStore(defaults: suite),
      outbox: outbox,
      ledger: StopVisitLedger(defaults: suite),
      accountID: { "me" },
      delay: { _ in },
      pause: ManualDelay().closure,
      now: { clock.now() }
    )
    await marks.failAlways(TripRPCError(code: .unavailable, message: "down"))
    await store.mark(stopID: "a", .done)
    #expect(outbox.all(now: clock.now()).map(\.stopID) == ["a"])

    var edited = trip
    edited.version += 1
    edited.days[0].stops[0].status = .skipped
    edited.days[0].stops[0].statusAt = .init(date: clock.now().addingTimeInterval(60))
    store.adoptEdited(edited)
    #expect(store.status(ofStop: "a") == .skipped)
    #expect(outbox.all(now: clock.now()).isEmpty)
  }
}
