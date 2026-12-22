import Connect
import Foundation
import LociConnectProto
import SwiftProtobuf
import Testing

@testable import loci

/// CompleteTripDay as the heal calls it: logged, failing where told, and the
/// trip finished by the day named.
@MainActor private final class DayStamps {
  var calls: [String] = []
  var failsOn: String?
  var finishesOn = "d2"
  var points: Int32 = 30

  var completeDay: @Sendable (String, String) async throws(TripRPCError) -> Loci_Gamification_CompleteTripDayResponse {
    { _, day throws(TripRPCError) in try await self.answer(day) }
  }

  private func answer(_ day: String) throws(TripRPCError) -> Loci_Gamification_CompleteTripDayResponse {
    calls.append(day)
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
    #expect(await heal.heal(doneAndSkippedNoStamps) == .init(finishPoints: 30))
    #expect(stamps.calls == ["d1", "d2"])
    #expect(await heal.heal(doneAndSkippedNoStamps) == nil)
    #expect(stamps.calls.count == 2)
  }

  /// The server's marks decide whether the day is finished, not this phone's count.
  @Test func theRequestCountsNoStops() {
    let request = TripProgressClient.completeDayRequest(tripID: "t1", dayID: "d1", timezone: "Europe/Lisbon")
    #expect(request.tripID == "t1")
    #expect(request.dayID == "d1")
    #expect(request.stopsDone == 0)
    #expect(request.timezone == "Europe/Lisbon")
  }

  @Test func aFinishThatPaysNothingIsStillAFinish() async {
    let stamps = DayStamps()
    stamps.points = 0
    #expect(await FinishHeal(completeDay: stamps.completeDay).heal(doneAndSkippedNoStamps) == .init(finishPoints: 0))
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
    #expect(await FinishHeal(completeDay: stamps.completeDay).heal(stamped) == .init(finishPoints: 30))
    #expect(stamps.calls == ["d2"])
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
    #expect(stamps.calls == ["d1"])
    // Used: a failed run is not tried again on this screen.
    #expect(await heal.heal(doneAndSkippedNoStamps) == nil)
    #expect(stamps.calls.count == 1)
  }

  @Test func aDayStampedBeforeAFailureIsStillSaid() async {
    let stamps = DayStamps()
    stamps.failsOn = "d2"
    #expect(await FinishHeal(completeDay: stamps.completeDay).heal(doneAndSkippedNoStamps) == .init(finishPoints: nil))
    #expect(stamps.calls == ["d1", "d2"])
  }
}
