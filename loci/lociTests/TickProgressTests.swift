import Connect
import Foundation
import LociConnectProto
import SwiftProtobuf
import Testing

@testable import loci

/// MarkStop that records what it took and answers from a script: each call takes the next
/// answer, and with none left it takes the tick and pays nothing.
private final class ScriptedMarks: @unchecked Sendable {
  private let lock = NSLock()
  private var answers: [Result<Loci_Gamification_MarkStopResponse, TripRPCError>] = []
  private var taken: [StopMark] = []

  var sent: [StopMark] { lock.withLock { taken } }

  func answer(_ next: [Result<Loci_Gamification_MarkStopResponse, TripRPCError>]) { lock.withLock { answers = next } }

  var client: StopMarkClient {
    StopMarkClient { mark throws(TripRPCError) in try self.mark(mark) }
  }

  private func mark(_ mark: StopMark) throws(TripRPCError) -> Loci_Gamification_MarkStopResponse {
    let next: Result<Loci_Gamification_MarkStopResponse, TripRPCError>? = lock.withLock { answers.isEmpty ? nil : answers.removeFirst() }
    var response = Loci_Gamification_MarkStopResponse()
    response.status = mark.status.proto
    if let next {
      switch next {
      case .success(let scripted): response = scripted
      case .failure(let error): throw error
      }
    }
    lock.withLock { taken.append(mark) }
    return response
  }
}

/// What the store celebrated, in order.
@MainActor private final class Celebrations {
  var seen: [TickAnswer] = []
}

@MainActor @Suite(.serialized) struct TickProgressTests {
  private typealias Fixtures = LiveDayFixtures

  private let down = TripRPCError(code: .unavailable, message: "down")

  private struct Rig {
    let store: LiveDayStore
    let marks: ScriptedMarks
    let clock: FakeClock
    let celebrations: Celebrations
    /// When the rig was built: every tick made before the clock moves carries it.
    let t0: Date
  }

  /// Day 1 shows a (done), b, c and h (done, seen before this trip); day 2 has d; day 3 has f.
  private func trip() -> Loci_Trip_TripDraft {
    var seenBefore = Fixtures.stop("h", north: 3, status: .done)
    seenBefore.fromHistory = true
    var trip = Fixtures.trip([
      Fixtures.day("d1", [Fixtures.stop("a", status: .done), Fixtures.stop("b", north: 1), Fixtures.stop("c", north: 2), seenBefore]),
      Fixtures.day("d2", [Fixtures.stop("d", north: 4)], number: 2),
      Fixtures.day("d3", [Fixtures.stop("f", north: 5)], number: 3),
    ])
    trip.title = "Lisbon days"
    return trip
  }

  private func rig(_ trip: Loci_Trip_TripDraft? = nil) -> Rig {
    let suite = UserDefaults(suiteName: "tick-progress-\(UUID().uuidString)") ?? .standard
    let marks = ScriptedMarks()
    let clock = FakeClock()
    let directions = FakeDirections()
    let celebrations = Celebrations()
    let cache = RouteLegCache(directions: directions.closure, pacing: .init(limit: 10_000), now: { clock.now() }, sleep: { clock.sleep($0) })
    let store = LiveDayStore(
      trip: trip ?? self.trip(),
      dayID: "d1",
      client: FakeTripServer(trip ?? self.trip()).client,
      marks: marks.client,
      cache: cache,
      preferences: OriginStore(defaults: suite),
      outbox: StopMarkOutbox(defaults: suite),
      ledger: StopVisitLedger(defaults: suite),
      accountID: { "me" },
      delay: { _ in },
      pause: { _ in },
      now: { clock.now() },
      celebrate: { celebrations.seen.append($0) }
    )
    return Rig(store: store, marks: marks, clock: clock, celebrations: celebrations, t0: clock.now())
  }

  private func stop(_ id: String, in trip: Loci_Trip_TripDraft) -> Loci_Trip_TripStop {
    trip.days.flatMap(\.stops).first { $0.id == id } ?? Loci_Trip_TripStop()
  }

  private func response(points: Int32 = 0, dayFinished: Bool = false, tripFinished: Bool = false) -> Loci_Gamification_MarkStopResponse {
    var response = Loci_Gamification_MarkStopResponse()
    response.status = .done
    response.pointsAwarded = points
    response.dayFinished = dayFinished
    response.tripFinished = tripFinished
    return response
  }

  private func answer(tripFinished: Bool = false, dayFinished: Bool = false, points: Int32) -> TickAnswer {
    let mark = StopMark(accountID: "me", tripID: "t1", dayID: "d1", stopID: "a", status: .done, markedAt: Date(timeIntervalSince1970: 1_800_000_000))
    let response = response(points: points, dayFinished: dayFinished, tripFinished: tripFinished)
    return TickAnswer(mark: mark, response: response, dayNumber: 1, tripTitle: "Lisbon")
  }

  // MARK: A tick on any day

  @Test func aTickOnAnotherDayKeepsTheDayShownAndSendsItsOwnDay() async {
    let rig = rig()
    await rig.store.markAnywhere(stopID: "f", .done)
    #expect(rig.store.dayID == "d1")
    #expect(rig.marks.sent.last?.dayID == "d3")
    #expect(rig.marks.sent.last?.stopID == "f")
    #expect(rig.store.status(ofStop: "f") == .done)
    // Celebrated as day 3's, not as the day on screen.
    #expect(rig.celebrations.seen.map(\.dayNumber) == [3])
    #expect(rig.celebrations.seen.last?.tripTitle == "Lisbon days")
  }

  @Test func aTickThatChangesNothingSendsNothing() async {
    let rig = rig()
    await rig.store.markAnywhere(stopID: "a", .done)
    #expect(rig.marks.sent.isEmpty)
    #expect(rig.celebrations.seen.isEmpty)
  }

  @Test func aTickOnATripSomeoneElseOwnsSendsNothing() async {
    var trip = trip()
    trip.owner.id = "someone-else"
    trip.viewerRole = .viewer
    let rig = rig(trip)
    await rig.store.markAnywhere(stopID: "f", .done)
    #expect(rig.marks.sent.isEmpty)
    #expect(rig.store.status(ofStop: "f") == .open)
  }

  @Test func aRealTickClearsSeenBeforeOnTheCopyInHand() async {
    let rig = rig()
    await rig.store.markAnywhere(stopID: "h", .open)
    #expect(stop("h", in: rig.store.queue.server).fromHistory == false)
    await rig.store.markAnywhere(stopID: "h", .done)
    #expect(stop("h", in: rig.store.queue.server).fromHistory == false)
    #expect(rig.store.status(ofStop: "h") == .done)
  }

  // MARK: Celebrated once per answer

  @Test func everyAnswerOfAFlushIsCelebrated() async {
    let rig = rig()
    rig.marks.answer([.failure(down), .failure(down), .success(response(points: 10, dayFinished: true)), .success(response(points: 10))])
    await rig.store.mark(stopID: "b", .done)
    rig.clock.advance(60)
    await rig.store.mark(stopID: "c", .done)
    #expect(rig.store.isOffline)
    #expect(rig.celebrations.seen.isEmpty)

    await rig.store.flushTicks()
    #expect(rig.celebrations.seen.count == 2)
    #expect(rig.celebrations.seen.map(\.mark.stopID) == ["b", "c"])
    #expect(rig.celebrations.seen.first?.response.dayFinished == true)
    #expect(rig.celebrations.seen.first?.dayNumber == 1)
  }

  @Test func aTickAnsweredOnlineIsCelebratedOnce() async {
    let rig = rig()
    rig.marks.answer([.success(response(points: 10))])
    await rig.store.mark(stopID: "b", .done)
    #expect(rig.celebrations.seen.count == 1)
    #expect(rig.store.lastMark == rig.celebrations.seen.last?.response)
  }

  @Test func aKeptTickIsLaterSentWithItsOwnDayAndTime() async {
    let rig = rig()
    rig.marks.answer([.failure(down)])
    await rig.store.markAnywhere(stopID: "f", .done)
    #expect(rig.store.isUnsent("f"))
    #expect(rig.marks.sent.isEmpty)

    rig.clock.advance(3600)
    await rig.store.flushTicks()
    #expect(rig.marks.sent.last?.dayID == "d3")
    #expect(rig.marks.sent.last?.markedAt == rig.t0)
    #expect(rig.marks.sent.last.map { StopMarkAPI.request(for: $0).markedAt.date } == rig.t0)
    #expect(!rig.store.isUnsent("f"))
  }

  // MARK: The chip

  @Test func theChipForATick() {
    let c = FinishToast.chip
    #expect(c(false, false, false, 8, 1, "Lisbon", false) == .init(label: "Stop done", points: 8))
    // Switch off: as today.
    #expect(c(true, true, true, 0, 1, "Lisbon", false) == nil)
    #expect(c(true, true, true, 20, 2, "Lisbon", true) == .init(label: "Every stop · Lisbon", points: 0))
    // Pays nothing, still said.
    #expect(c(true, true, false, 0, 2, "Lisbon", true) == .init(label: "Trip finished", points: 0))
    #expect(c(true, false, false, 12, 2, "Lisbon", true) == .init(label: "Day 2 finished", points: 12))
    #expect(c(false, false, false, 0, 2, "Lisbon", true) == nil)
    // No title: every stop falls through to the trip, and a day with no number to the stop.
    #expect(c(false, true, true, 5, 2, "", true) == .init(label: "Trip finished", points: 5))
    #expect(c(true, false, false, 7, nil, "Lisbon", true) == .init(label: "Stop done", points: 7))
  }

  @Test func aChipWithNoPointsIsStillShown() {
    let feedback = PointsFeedback()
    TickCelebration.show(answer(tripFinished: true, points: 0), progressOn: true, feedback: feedback)
    #expect(feedback.current?.label == "Trip finished")
    #expect(feedback.current?.points == 0)
    #expect(feedback.current?.symbol == "flag.checkered")
    #expect(feedback.revision == 1)
  }

  @Test func withTheSwitchOffATickShowsTodaysChip() {
    let feedback = PointsFeedback()
    TickCelebration.show(answer(tripFinished: true, points: 8), progressOn: false, feedback: feedback)
    #expect(feedback.current?.label == "Stop done")
    #expect(feedback.current?.points == 8)

    let quiet = PointsFeedback()
    TickCelebration.show(answer(tripFinished: true, points: 0), progressOn: false, feedback: quiet)
    #expect(quiet.current == nil)
  }

  // MARK: A burst of answers

  @Test func aFinishIsNotCoveredByAPlainChipThatFollowsIt() {
    let feedback = PointsFeedback()
    TickCelebration.show(answer(dayFinished: true, points: 12), progressOn: true, feedback: feedback)
    TickCelebration.show(answer(points: 10), progressOn: true, feedback: feedback)
    #expect(feedback.current?.label == "Day 1 finished")
    #expect(feedback.current?.points == 12)
    // The plain chip waits its turn.
    feedback.dismiss()
    #expect(feedback.current?.label == "Stop done")
    #expect(feedback.current?.points == 10)
    feedback.dismiss()
    #expect(feedback.current == nil)
  }

  @Test func plainChipsWaitingBehindAFinishReplaceEachOther() {
    let feedback = PointsFeedback()
    TickCelebration.show(answer(dayFinished: true, points: 0), progressOn: true, feedback: feedback)
    TickCelebration.show(answer(points: 8), progressOn: true, feedback: feedback)
    TickCelebration.show(answer(points: 10), progressOn: true, feedback: feedback)
    #expect(feedback.current?.label == "Day 1 finished")
    feedback.dismiss()
    #expect(feedback.current?.points == 10)
    feedback.dismiss()
    #expect(feedback.current == nil)
  }

  @Test func aLaterFinishWaitsItsTurn() {
    let feedback = PointsFeedback()
    TickCelebration.show(answer(dayFinished: true, points: 12), progressOn: true, feedback: feedback)
    TickCelebration.show(answer(tripFinished: true, points: 0), progressOn: true, feedback: feedback)
    #expect(feedback.current?.label == "Day 1 finished")
    feedback.dismiss()
    #expect(feedback.current?.label == "Trip finished")
    feedback.dismiss()
    #expect(feedback.current == nil)
  }

  @Test func withTheSwitchOffTheNewestChipWinsAsBefore() {
    let feedback = PointsFeedback()
    TickCelebration.show(answer(dayFinished: true, points: 8), progressOn: false, feedback: feedback)
    TickCelebration.show(answer(points: 10), progressOn: false, feedback: feedback)
    #expect(feedback.current?.label == "Stop done")
    #expect(feedback.current?.points == 10)
    feedback.dismiss()
    #expect(feedback.current == nil)
  }

  @Test func aFinishSaysOnlyTheTripsHalf() {
    let feedback = PointsFeedback()
    TickCelebration.finish(tripFinished: true, everyStop: false, points: 15, tripTitle: "Lisbon", feedback: feedback)
    #expect(feedback.current?.label == "Trip finished")
    #expect(feedback.current?.points == 15)

    let every = PointsFeedback()
    TickCelebration.finish(tripFinished: true, everyStop: true, points: 0, tripTitle: "Lisbon", feedback: every)
    #expect(every.current?.label == "Every stop · Lisbon")

    let quiet = PointsFeedback()
    TickCelebration.finish(tripFinished: false, everyStop: false, points: 15, tripTitle: "Lisbon", feedback: quiet)
    TickCelebration.finish(tripFinished: false, everyStop: true, points: 15, tripTitle: "", feedback: quiet)
    #expect(quiet.current == nil)
  }
}
