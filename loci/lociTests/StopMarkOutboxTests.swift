import Connect
import Foundation
import LociConnectProto
import SwiftProtobuf
import Testing

@testable import loci

struct StopMarkAPITests {
  @Test func requestCarriesTheStopTheStatusAndTheZone() {
    let mark = StopMark(accountID: "me", tripID: "t1", dayID: "d1", stopID: "s1", status: .skipped, markedAt: Date())
    let request = StopMarkAPI.request(for: mark, timezone: "Europe/Lisbon")
    #expect(request.tripID == "t1")
    #expect(request.dayID == "d1")
    #expect(request.stopID == "s1")
    #expect(request.status == .skipped)
    #expect(request.timezone == "Europe/Lisbon")
    // Re-opening is sent as OPEN, never as unspecified, which the server refuses.
    var reopened = mark
    reopened.status = .open
    #expect(StopMarkAPI.request(for: reopened).status == .open)
    #expect(!StopMarkAPI.request(for: reopened).timezone.isEmpty)
  }

  @Test func everyTickCarriesTheTimeItWasMade() {
    let made = Date(timeIntervalSince1970: 1_800_000_000)
    for status in [LiveStopStatus.done, .skipped, .open] {
      let mark = StopMark(accountID: "me", tripID: "t1", dayID: "d1", stopID: "s1", status: status, markedAt: made)
      let request = StopMarkAPI.request(for: mark, timezone: "UTC")
      #expect(request.hasMarkedAt)
      #expect(request.markedAt.date == made)
    }
  }

  @Test func noNetworkIsKeptAndTheServersNoIsRefused() {
    let offline: [Code?] = [.unavailable, .deadlineExceeded, .unknown, .canceled, nil]
    for code in offline {
      #expect(StopMarkFailure(TripRPCError(code: code, message: "")) == .offline)
    }
    let refused: [Code] = [.permissionDenied, .notFound, .invalidArgument, .failedPrecondition, .unauthenticated, .internalError]
    for code in refused {
      #expect(StopMarkFailure(TripRPCError(code: code, message: "")) == .refused)
    }
  }
}

@Suite(.serialized) struct StopMarkOutboxTests {
  private let start = Date(timeIntervalSince1970: 1_800_000_000)

  private func outbox() -> StopMarkOutbox {
    StopMarkOutbox(defaults: UserDefaults(suiteName: "stop-marks-\(UUID().uuidString)") ?? .standard)
  }

  private func mark(
    _ stop: String,
    _ status: LiveStopStatus,
    after seconds: TimeInterval = 0,
    trip: String = "t1",
    account: String = "me"
  ) -> StopMark {
    StopMark(accountID: account, tripID: trip, dayID: "d1", stopID: stop, status: status, markedAt: start.addingTimeInterval(seconds))
  }

  @Test func theLastStatePerStopWins() {
    let outbox = outbox()
    outbox.put(mark("a", .done))
    outbox.put(mark("b", .skipped, after: 1))
    outbox.put(mark("a", .open, after: 2))
    outbox.put(mark("a", .done, trip: "t2"))

    #expect(outbox.marks(accountID: "me", tripID: "t1", now: start).map(\.stopID).sorted() == ["a", "b"])
    #expect(outbox.marks(accountID: "me", tripID: "t1", now: start).first { $0.stopID == "a" }?.status == .open)
    #expect(outbox.all(now: start).count == 3)
  }

  @Test func removingAnAnsweredTickLeavesANewerOneForTheStop() {
    let outbox = outbox()
    let old = mark("a", .done)
    outbox.put(old)
    let newer = mark("a", .skipped, after: 5)
    outbox.put(newer)
    outbox.remove(old)
    #expect(outbox.all(now: start) == [newer])
    outbox.remove(newer)
    #expect(outbox.all(now: start).isEmpty)
  }

  @Test func aTickNobodyCouldSendForAWeekIsGivenUpOn() {
    let outbox = outbox()
    outbox.put(mark("a", .done))
    #expect(outbox.all(now: start.addingTimeInterval(6 * 24 * 3600)).count == 1)
    #expect(outbox.all(now: start.addingTimeInterval(8 * 24 * 3600)).isEmpty)
  }

  @Test func flushSendsOldestFirstAndForgetsWhatWasAnswered() async {
    let outbox = outbox()
    let marks = FakeMarks()
    outbox.put(mark("b", .skipped, after: 60))
    outbox.put(mark("a", .done))
    outbox.put(mark("other trip", .done, trip: "t2"))

    let result = await outbox.flush(accountID: "me", tripID: "t1", using: marks.client)
    #expect(result.sent.map(\.mark.stopID) == ["a", "b"])
    #expect(await marks.sent.map(\.stopID) == ["a", "b"])
    #expect(result.sent.map(\.response.pointsAwarded) == [10, 0])
    #expect(!result.isOffline)
    #expect(outbox.all(now: start).map(\.tripID) == ["t2"])
  }

  @Test func twoAccountsKeepTheirOwnTickForTheSameStop() async {
    let outbox = outbox()
    let marks = FakeMarks()
    outbox.put(mark("a", .done, account: "ana"))
    outbox.put(mark("a", .skipped, after: 1, account: "rui"))
    #expect(outbox.marks(accountID: "ana", tripID: "t1", now: start).map(\.status) == [.done])
    #expect(outbox.marks(accountID: "rui", tripID: "t1", now: start).map(\.status) == [.skipped])

    _ = await outbox.flush(accountID: "rui", tripID: "t1", using: marks.client)
    #expect(await marks.sent.map(\.accountID) == ["rui"])
    #expect(outbox.all(now: start).map(\.accountID) == ["ana"])
  }

  @Test func aFlushStopsWhenTheAccountChanges() async {
    let outbox = outbox()
    let marks = FakeMarks()
    outbox.put(mark("a", .done))
    outbox.put(mark("b", .done, after: 1))
    var asked = 0
    let result = await outbox.flush(accountID: "me", tripID: "t1", using: marks.client) {
      asked += 1
      return asked == 1
    }
    #expect(result.sent.map(\.mark.stopID) == ["a"])
    #expect(outbox.all(now: start).map(\.stopID) == ["b"])
  }

  @Test func flushStopsWhileStillOfflineAndKeepsTheRest() async {
    let outbox = outbox()
    let marks = FakeMarks()
    await marks.failNext([nil, TripRPCError(code: .unavailable, message: "down")])
    outbox.put(mark("a", .done))
    outbox.put(mark("b", .done, after: 1))
    outbox.put(mark("c", .done, after: 2))

    let result = await outbox.flush(accountID: "me", tripID: "t1", using: marks.client)
    #expect(result.sent.map(\.mark.stopID) == ["a"])
    #expect(result.isOffline)
    #expect(outbox.all(now: start).map(\.stopID) == ["b", "c"])
  }

  @Test func aRefusedTickIsForgottenAndReported() async {
    let outbox = outbox()
    let marks = FakeMarks()
    await marks.failNext([TripRPCError(code: .permissionDenied, message: "not yours")])
    outbox.put(mark("a", .done))
    outbox.put(mark("b", .done, after: 1))

    let result = await outbox.flush(accountID: "me", tripID: "t1", using: marks.client)
    #expect(result.refused.map(\.stopID) == ["a"])
    #expect(result.sent.map(\.mark.stopID) == ["b"])
    #expect(outbox.all(now: start).isEmpty)
  }
}
