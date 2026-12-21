import Connect
import Foundation
import LociConnectProto
import SwiftProtobuf
import Testing

@testable import loci

/// CompleteTripDay as the heal calls it: logged, failing where told, and the
/// trip finished by the day named.
@MainActor private final class DayStamps {
  var calls: [(dayID: String, stopsDone: Int)] = []
  var failsOn: String?
  var finishesOn = "d2"
  var points: Int32 = 30

  var completeDay: @Sendable (String, String, Int) async throws(TripRPCError) -> Loci_Gamification_CompleteTripDayResponse {
    { _, day, done throws(TripRPCError) in try await self.answer(day, done) }
  }

  private func answer(_ day: String, _ done: Int) throws(TripRPCError) -> Loci_Gamification_CompleteTripDayResponse {
    calls.append((day, done))
    if day == failsOn { throw TripRPCError(code: .unavailable, message: "offline") }
    var response = Loci_Gamification_CompleteTripDayResponse()
    response.tripCompleted = day == finishesOn
    response.pointsAwarded = day == finishesOn ? points : 5
    return response
  }
}

@MainActor struct FinishHealTests {
  private typealias Fixtures = LiveDayFixtures

  /// Day 1: a done, b skipped. Day 2: c done. Nothing stamped, no finish.
  private var doneAndSkippedNoStamps: Loci_Trip_TripDraft {
    Fixtures.trip([
      Fixtures.day("d1", [Fixtures.stop("a", status: .done), Fixtures.stop("b", status: .skipped)]),
      Fixtures.day("d2", [Fixtures.stop("c", status: .done)], number: 2),
    ])
  }

  private var oneOpen: Loci_Trip_TripDraft {
    var trip = doneAndSkippedNoStamps
    trip.days[1].stops[0].status = .unspecified
    return trip
  }

  @Test func stampsEachUnstampedDayOnceAndSaysWhatTheFinishPaid() async {
    let stamps = DayStamps()
    let heal = FinishHeal(completeDay: stamps.completeDay)
    #expect(await heal.heal(doneAndSkippedNoStamps) == 30)
    #expect(stamps.calls.map(\.dayID) == ["d1", "d2"])
    #expect(stamps.calls.map(\.stopsDone) == [1, 1])
    #expect(await heal.heal(doneAndSkippedNoStamps) == nil)
    #expect(stamps.calls.count == 2)
  }

  @Test func aFinishThatPaysNothingIsStillAFinish() async {
    let stamps = DayStamps()
    stamps.points = 0
    #expect(await FinishHeal(completeDay: stamps.completeDay).heal(doneAndSkippedNoStamps) == 0)
  }

  @Test func asksNothingWhileAStopIsOpenAndCanStillHealLater() async {
    let stamps = DayStamps()
    let heal = FinishHeal(completeDay: stamps.completeDay)
    #expect(await heal.heal(oneOpen) == nil)
    #expect(stamps.calls.isEmpty)
    _ = await heal.heal(doneAndSkippedNoStamps)
    #expect(stamps.calls.count == 2)
  }

  @Test func aStampedDayOrAFinishedTripIsNotAskedFor() async {
    let stamps = DayStamps()
    var stamped = doneAndSkippedNoStamps
    stamped.days[0].completedAt = .init(date: .now)
    #expect(await FinishHeal(completeDay: stamps.completeDay).heal(stamped) == 30)
    #expect(stamps.calls.map(\.dayID) == ["d2"])
    var finished = doneAndSkippedNoStamps
    finished.finishedAt = .init(date: .now)
    #expect(await FinishHeal(completeDay: stamps.completeDay).heal(finished) == nil)
    #expect(stamps.calls.count == 1)
  }

  @Test func anErrorEndsTheRun() async {
    let stamps = DayStamps()
    stamps.failsOn = "d1"
    let heal = FinishHeal(completeDay: stamps.completeDay)
    #expect(await heal.heal(doneAndSkippedNoStamps) == nil)
    #expect(stamps.calls.map(\.dayID) == ["d1"])
    // Used: a failed run is not tried again on this screen.
    #expect(await heal.heal(doneAndSkippedNoStamps) == nil)
    #expect(stamps.calls.count == 1)
  }
}
