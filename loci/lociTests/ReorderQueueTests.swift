import Connect
import Foundation
import LociConnectProto
import Testing

@testable import loci

struct ReorderReplayTests {
  @Test func wantedOrderWithAStopAddedAndOneRemovedElsewhere() {
    // Wanted d,a,b,c. Elsewhere b was removed and x was added after a.
    #expect(ReorderReplay.merge(wanted: ["d", "a", "b", "c"], server: ["a", "x", "c", "d"]) == ["d", "a", "x", "c"])
  }

  @Test func aNewcomerKeepsItsPlaceAfterTheStopItFollows() {
    #expect(ReorderReplay.merge(wanted: ["b", "a"], server: ["x", "a", "b"]) == ["x", "b", "a"])
    #expect(ReorderReplay.merge(wanted: ["b", "a"], server: ["a", "x", "y", "b"]) == ["b", "a", "x", "y"])
    #expect(ReorderReplay.merge(wanted: ["c", "b", "a"], server: ["a", "b", "c", "x"]) == ["c", "x", "b", "a"])
  }

  @Test func nothingChangedElsewhereIsTheWantedOrder() {
    #expect(ReorderReplay.merge(wanted: ["c", "a", "b"], server: ["a", "b", "c"]) == ["c", "a", "b"])
    #expect(ReorderReplay.merge(wanted: ["a", "b"], server: []).isEmpty)
  }
}

@MainActor struct ReorderQueueTests {
  private typealias Fixtures = LiveDayFixtures
  private typealias Support = LiveDayTestSupport

  private struct Rig {
    let queue: ReorderQueue
    let server: FakeTripServer
    let delay: ManualDelay
  }

  private func rig(_ trip: Loci_Trip_TripDraft) -> Rig {
    let server = FakeTripServer(trip)
    let delay = ManualDelay()
    return Rig(queue: ReorderQueue(trip: trip, client: server.client, delay: delay.closure), server: server, delay: delay)
  }

  private func rig(_ ids: [String] = ["a", "b", "c"]) -> Rig { rig(Fixtures.trip(stops: ids)) }

  private func settled(_ queue: ReorderQueue) async -> Bool {
    await Support.eventually { !queue.hasUnsaved }
  }

  private let down = TripRPCError(code: .unavailable, message: "down")

  // MARK: The wait and the save

  @Test func aDropShowsAtOnceAndOneSaveFollowsTheLastDrop() async {
    let rig = rig()
    rig.queue.drop(stopID: "a", toIndex: 2, dayID: "d1")
    rig.queue.drop(stopID: "c", toIndex: 0, dayID: "d1")

    #expect(Fixtures.order(rig.queue.trip) == ["c", "b", "a"])
    #expect(Fixtures.order(rig.queue.server) == ["a", "b", "c"])
    #expect(await Support.eventually { await rig.delay.asked.count == 2 })
    #expect(await rig.delay.asked == [.milliseconds(600), .milliseconds(600)])
    #expect(await rig.server.saveCalls.isEmpty)

    await rig.delay.fire(afterAsks: 2)
    #expect(await settled(rig.queue))
    #expect(await rig.server.saveCalls == ["reorder:d1:c,b,a:v1"])
    #expect(Fixtures.order(rig.queue.trip) == ["c", "b", "a"])
    #expect(rig.queue.server.version == 2)
    // The answer has no viewer role; the one the trip was read with is kept.
    #expect(rig.queue.trip.viewerRole == .owner)
    #expect(rig.queue.notice == nil)
  }

  @Test func dropsDuringASaveGoIntoTheNextOneAndNeverTwoInFlight() async {
    let rig = rig()
    await rig.server.saves.hold()
    rig.queue.drop(stopID: "a", toIndex: 2, dayID: "d1")
    await rig.delay.fire(afterAsks: 1)
    await rig.server.saves.arrived(1)

    rig.queue.drop(stopID: "c", toIndex: 0, dayID: "d1")
    rig.queue.drop(stopID: "a", toIndex: 0, dayID: "d1")
    #expect(Fixtures.order(rig.queue.trip) == ["a", "c", "b"])
    // Their wait ends while the first save is still out: nothing more is sent.
    #expect(await Support.eventually { await rig.delay.asked.count == 3 })
    await rig.delay.fire(afterAsks: 3)
    for _ in 0..<200 { await Task.yield() }
    #expect(await rig.server.saveCalls == ["reorder:d1:b,c,a:v1"])

    await rig.server.saves.releaseWaiting()
    await rig.server.saves.arrived(2)
    // One save for both drops, with the version the first answer brought.
    #expect(await rig.server.saveCalls == ["reorder:d1:b,c,a:v1", "reorder:d1:a,c,b:v2"])
    await rig.server.saves.open()
    #expect(await settled(rig.queue))
    #expect(Fixtures.order(rig.queue.trip) == ["a", "c", "b"])
    #expect(Fixtures.order(await rig.server.trip) == ["a", "c", "b"])
    #expect(rig.queue.server.version == 3)
  }

  @Test func aLateAnswerWithUnsavedDropsDoesNotMakeTheListJumpBack() async {
    let rig = rig()
    await rig.server.saves.hold()
    rig.queue.drop(stopID: "a", toIndex: 2, dayID: "d1")
    await rig.delay.fire(afterAsks: 1)
    await rig.server.saves.arrived(1)

    rig.queue.drop(stopID: "c", toIndex: 0, dayID: "d1")
    #expect(Fixtures.order(rig.queue.trip) == ["c", "b", "a"])

    // The first save's answer (b,c,a) lands while the second drop is unsaved.
    await rig.server.saves.releaseWaiting()
    #expect(await Support.eventually { rig.queue.server.version == 2 })
    #expect(Fixtures.order(rig.queue.server) == ["b", "c", "a"])
    #expect(Fixtures.order(rig.queue.trip) == ["c", "b", "a"])
    #expect(await rig.server.saveCalls.count == 1)

    await rig.server.saves.open()
    await rig.delay.fire(afterAsks: 2)
    #expect(await settled(rig.queue))
    #expect(await rig.server.saveCalls == ["reorder:d1:b,c,a:v1", "reorder:d1:c,b,a:v2"])
  }

  @Test func aTripReadElsewhereKeepsUnsavedDropsOnTop() async {
    let rig = rig()
    rig.queue.drop(stopID: "c", toIndex: 0, dayID: "d1")
    await rig.server.editElsewhere { $0.title = "Renamed" }
    rig.queue.adopt(await rig.server.trip)

    #expect(rig.queue.server.version == 2)
    #expect(rig.queue.trip.title == "Renamed")
    #expect(Fixtures.order(rig.queue.trip) == ["c", "a", "b"])

    // An older copy is not taken.
    rig.queue.adopt(Fixtures.trip(stops: ["a", "b", "c"], version: 1))
    #expect(rig.queue.server.version == 2)

    await rig.queue.flush()
    #expect(await rig.server.saveCalls == ["reorder:d1:c,a,b:v2"])
  }

  @Test func aSaveAnswerDoesNotReplaceANewerTripThatArrivedMeanwhile() async {
    let gate = Gate()
    await gate.hold()
    let stale = Fixtures.trip(stops: ["b", "c", "a"], version: 2)
    var client = FakeTripServer(stale).client
    client.reorder = { _, _, _, _ throws(TripRPCError) in
      await gate.pass()
      return stale
    }
    let queue = ReorderQueue(trip: Fixtures.trip(stops: ["a", "b", "c"]), client: client, delay: { _ in })
    queue.drop(stopID: "a", toIndex: 2, dayID: "d1")
    await gate.arrived(1)

    // A reload brings version 5 while the save is out; its answer says 2.
    queue.adopt(Fixtures.trip(stops: ["c", "b", "a", "x"], version: 5))
    await gate.open()
    #expect(await settled(queue))
    #expect(queue.server.version == 5)
    #expect(Fixtures.order(queue.trip) == ["c", "b", "a", "x"])
  }

  @Test func dropsThatCancelOutSendNothing() async {
    let rig = rig()
    rig.queue.drop(stopID: "a", toIndex: 1, dayID: "d1")
    rig.queue.drop(stopID: "a", toIndex: 0, dayID: "d1")
    // Letting go where the stop already is is not a drop.
    rig.queue.drop(stopID: "a", toIndex: 0, dayID: "d1")
    #expect(rig.queue.pending.count == 2)

    await rig.queue.flush()
    #expect(!rig.queue.hasUnsaved)
    #expect(await rig.server.saveCalls.isEmpty)
  }

  // MARK: Conflict

  @Test func aConflictRefetchesAndReappliesTheWantedOrderOnce() async {
    let rig = rig(["a", "b", "c", "d"])
    // Elsewhere: b removed, x added after a.
    await rig.server.editElsewhere { trip in
      trip.days[0] = Fixtures.day("d1", ["a", "x", "c", "d"].map { Fixtures.stop($0) })
    }

    rig.queue.drop(stopID: "d", toIndex: 0, dayID: "d1")
    await rig.delay.fire(afterAsks: 1)
    #expect(await settled(rig.queue))

    #expect(await rig.server.log == ["reorder:d1:d,a,b,c:v1", "get", "reorder:d1:d,a,x,c:v2"])
    #expect(Fixtures.order(rig.queue.trip) == ["d", "a", "x", "c"])
    #expect(rig.queue.server.version == 3)
    #expect(rig.queue.notice == nil)
  }

  @Test func aRetryThatFailsShowsTheServerOrderAndTellsTheTraveller() async {
    let rig = rig()
    await rig.server.editElsewhere { trip in
      trip.days[0] = Fixtures.day("d1", ["a", "x", "b", "c"].map { Fixtures.stop($0) })
    }
    // The first save meets the version conflict; the retry is refused too.
    await rig.server.failNextSaves([nil, TripRPCError(code: .failedPrecondition, message: "version conflict")])

    rig.queue.drop(stopID: "c", toIndex: 0, dayID: "d1")
    await rig.delay.fire(afterAsks: 1)
    #expect(await settled(rig.queue))

    // One refetch, one retry, and no third try.
    #expect(await rig.server.log == ["reorder:d1:c,a,b:v1", "get", "reorder:d1:c,a,x,b:v2"])
    #expect(Fixtures.order(rig.queue.trip) == ["a", "x", "b", "c"])
    #expect(rig.queue.notice == ReorderQueue.conflictNotice)
    #expect(rig.queue.pending.isEmpty)
  }

  @Test func aConflictWhoseRefetchFailsKeepsTheLastServerOrder() async {
    let rig = rig()
    await rig.server.editElsewhere { $0.title = "Renamed" }
    await rig.server.failNextGets([down])

    rig.queue.drop(stopID: "c", toIndex: 0, dayID: "d1")
    await rig.queue.flush()

    #expect(await rig.server.log == ["reorder:d1:c,a,b:v1", "get"])
    #expect(Fixtures.order(rig.queue.trip) == ["a", "b", "c"])
    #expect(rig.queue.notice == ReorderQueue.failedNotice)
  }

  @Test func aConflictThatLeftNothingToChangeSavesNothingMore() async {
    let rig = rig()
    // Someone else already made the same change.
    await rig.server.editElsewhere { trip in
      trip.days[0] = Fixtures.day("d1", ["c", "a", "b"].map { Fixtures.stop($0) })
    }
    rig.queue.drop(stopID: "c", toIndex: 0, dayID: "d1")
    await rig.queue.flush()

    #expect(await rig.server.log == ["reorder:d1:c,a,b:v1", "get"])
    #expect(Fixtures.order(rig.queue.trip) == ["c", "a", "b"])
    #expect(rig.queue.notice == nil)
  }

  // MARK: Other failures

  @Test func aFailedSaveRevertsAndALaterDropIsTriedOnItsOwn() async {
    let rig = rig()
    await rig.server.saves.hold()
    await rig.server.failNextSaves([down])
    rig.queue.drop(stopID: "a", toIndex: 2, dayID: "d1")
    await rig.delay.fire(afterAsks: 1)
    await rig.server.saves.arrived(1)

    // Dropped while the save that is about to fail is in flight.
    rig.queue.drop(stopID: "c", toIndex: 0, dayID: "d1")
    #expect(Fixtures.order(rig.queue.trip) == ["c", "b", "a"])

    await rig.server.saves.releaseWaiting()
    #expect(await Support.eventually { rig.queue.notice != nil })
    #expect(rig.queue.notice == ReorderQueue.failedNotice)
    // Back on the last server order, with only the later drop on top.
    #expect(Fixtures.order(rig.queue.server) == ["a", "b", "c"])
    #expect(Fixtures.order(rig.queue.trip) == ["c", "a", "b"])

    await rig.server.saves.open()
    await rig.delay.fire(afterAsks: 2)
    #expect(await settled(rig.queue))
    #expect(await rig.server.saveCalls == ["reorder:d1:b,c,a:v1", "reorder:d1:c,a,b:v1"])
    #expect(Fixtures.order(await rig.server.trip) == ["c", "a", "b"])
  }

  @Test func aFailedSaveAloneRevertsToTheLastServerOrder() async {
    let rig = rig()
    await rig.server.failNextSaves([down])
    rig.queue.drop(stopID: "a", toIndex: 2, dayID: "d1")
    await rig.queue.flush()

    #expect(Fixtures.order(rig.queue.trip) == ["a", "b", "c"])
    #expect(rig.queue.notice == ReorderQueue.failedNotice)
    #expect(await rig.server.log == ["reorder:d1:b,c,a:v1"])
  }

  @Test func aCancelledSaveRevertsWithoutANotice() async {
    let rig = rig()
    await rig.server.failNextSaves([TripRPCError(code: .canceled, message: "gone")])
    rig.queue.drop(stopID: "a", toIndex: 2, dayID: "d1")
    await rig.queue.flush()
    #expect(rig.queue.notice == nil)
    #expect(Fixtures.order(rig.queue.trip) == ["a", "b", "c"])
  }

  // MARK: Leaving

  @Test func leavingFlushesAPendingSaveAtOnce() async {
    let rig = rig()
    rig.queue.drop(stopID: "a", toIndex: 2, dayID: "d1")
    await rig.queue.flush()

    #expect(await rig.server.saveCalls == ["reorder:d1:b,c,a:v1"])
    #expect(!rig.queue.hasUnsaved)

    // The wait that was running does not send it a second time.
    await rig.delay.fire(afterAsks: 1)
    for _ in 0..<200 { await Task.yield() }
    #expect(await rig.server.saveCalls.count == 1)
  }

  @Test func leavingDuringASaveSendsTheDropsMadeMeanwhile() async {
    let rig = rig()
    await rig.server.saves.hold()
    rig.queue.drop(stopID: "a", toIndex: 2, dayID: "d1")
    await rig.delay.fire(afterAsks: 1)
    await rig.server.saves.arrived(1)
    rig.queue.drop(stopID: "c", toIndex: 0, dayID: "d1")

    let leaving = Task { await rig.queue.flush() }
    await rig.server.saves.open()
    await leaving.value

    #expect(await rig.server.saveCalls == ["reorder:d1:b,c,a:v1", "reorder:d1:c,b,a:v2"])
    #expect(!rig.queue.hasUnsaved)
  }

  // MARK: Another day

  @Test func movingToAnotherDayGoesThroughTheSameQueueInOrder() async {
    let trip = Fixtures.trip([
      Fixtures.day("d1", [Fixtures.stop("a"), Fixtures.stop("b"), Fixtures.stop("c")]),
      Fixtures.day("d2", [Fixtures.stop("x")], number: 2),
    ])
    let rig = rig(trip)
    rig.queue.drop(stopID: "c", toIndex: 0, dayID: "d1")
    rig.queue.move(stopID: "a", toDayID: "d2", toIndex: 1)
    rig.queue.drop(stopID: "b", toIndex: 0, dayID: "d1")

    #expect(Fixtures.order(rig.queue.trip) == ["b", "c"])
    #expect(Fixtures.order(rig.queue.trip, day: "d2") == ["x", "a"])

    await rig.delay.fire(afterAsks: 3)
    #expect(await settled(rig.queue))
    #expect(await rig.server.saveCalls == ["reorder:d1:c,a,b:v1", "move:a->d2@1:v2", "reorder:d1:b,c:v3"])
    #expect(Fixtures.order(await rig.server.trip) == ["b", "c"])
    #expect(Fixtures.order(await rig.server.trip, day: "d2") == ["x", "a"])
  }

  @Test func aMoveReplaysAfterAConflict() {
    let trip = Fixtures.trip([
      Fixtures.day("d1", [Fixtures.stop("a")]),
      Fixtures.day("d2", [Fixtures.stop("x")], number: 2),
    ])
    let move = ReorderQueue.Save.move(stopID: "a", toDayID: "d2", toIndex: 5)
    #expect(ReorderQueue.replayed(move, on: trip) == .send(.move(stopID: "a", toDayID: "d2", toIndex: 1)))
    #expect(ReorderQueue.replayed(.move(stopID: "gone", toDayID: "d2", toIndex: 0), on: trip) == .impossible)
    #expect(ReorderQueue.replayed(.move(stopID: "x", toDayID: "d2", toIndex: 0), on: trip) == .alreadyThere)
    #expect(ReorderQueue.replayed(.reorder(dayID: "gone", wanted: ["a"]), on: trip) == .impossible)
  }

  // MARK: Removing and adding

  @Test func aRemovalShowsAtOnceAndGoesOutAfterTheReorderMadeBeforeIt() async {
    let rig = rig()
    rig.queue.drop(stopID: "a", toIndex: 2, dayID: "d1")
    rig.queue.remove(stopID: "b")
    #expect(Fixtures.order(rig.queue.trip) == ["c", "a"])

    // Nothing to merge a removal with: it does not wait, and takes the drop along.
    #expect(await settled(rig.queue))
    #expect(await rig.server.saveCalls == ["reorder:d1:b,c,a:v1", "remove:b:v2"])
    #expect(Fixtures.order(rig.queue.server) == ["c", "a"])
    #expect(rig.queue.notice == nil)
  }

  @Test func aRemovalNeverOverlapsASave() async {
    let rig = rig()
    await rig.server.saves.hold()
    rig.queue.drop(stopID: "a", toIndex: 2, dayID: "d1")
    await rig.delay.fire(afterAsks: 1)
    await rig.server.saves.arrived(1)

    rig.queue.remove(stopID: "c")
    for _ in 0..<200 { await Task.yield() }
    #expect(await rig.server.saveCalls == ["reorder:d1:b,c,a:v1"])
    #expect(Fixtures.order(rig.queue.trip) == ["b", "a"])

    await rig.server.saves.open()
    #expect(await settled(rig.queue))
    #expect(await rig.server.saveCalls == ["reorder:d1:b,c,a:v1", "remove:c:v2"])
  }

  @Test func aRemovalThatFailsPutsTheStopBackAndSaysSo() async {
    let rig = rig()
    await rig.server.failNextSaves([down])
    rig.queue.remove(stopID: "b")
    #expect(await settled(rig.queue))
    #expect(Fixtures.order(rig.queue.trip) == ["a", "b", "c"])
    #expect(rig.queue.notice == ReorderQueue.removeFailedNotice)
  }

  @Test func aRemovalAfterAConflictIsSentAgainUnlessTheStopIsAlreadyGone() async {
    let moved = rig()
    await moved.server.editElsewhere { $0 = TripOrder.applying(order: ["c", "b", "a"], dayID: "d1", to: $0) }
    moved.queue.remove(stopID: "b")
    #expect(await settled(moved.queue))
    #expect(await moved.server.saveCalls == ["remove:b:v1", "remove:b:v2"])
    #expect(Fixtures.order(moved.queue.trip) == ["c", "a"])
    #expect(moved.queue.notice == nil)

    let gone = rig()
    await gone.server.editElsewhere { $0 = TripOrder.removing("b", from: $0) }
    gone.queue.remove(stopID: "b")
    #expect(await settled(gone.queue))
    #expect(await gone.server.saveCalls == ["remove:b:v1"])
    #expect(Fixtures.order(gone.queue.trip) == ["a", "c"])
    #expect(gone.queue.notice == nil)
  }

  @Test func twoQuickRemovalsBothStick() async {
    let rig = rig(["a", "b", "c"])
    rig.queue.remove(stopID: "b")
    rig.queue.remove(stopID: "c")
    #expect(Fixtures.order(rig.queue.trip) == ["a"])
    #expect(await settled(rig.queue))
    #expect(await rig.server.saveCalls == ["remove:b:v1", "remove:c:v2"])
    #expect(Fixtures.order(rig.queue.server) == ["a"])
    #expect(rig.queue.notice == nil)
  }

  /// The server answers "stop not found" as InvalidArgument, not as a conflict.
  @Test func removingAStopTheServerNoLongerHasCountsAsDone() async {
    let rig = rig()
    await rig.server.editElsewhere { $0 = TripOrder.removing("b", from: $0) }
    await rig.server.failNextSaves([TripRPCError(code: .invalidArgument, message: "invalid trip edit: stop not found")])
    rig.queue.remove(stopID: "b")
    #expect(await settled(rig.queue))
    #expect(rig.queue.notice == nil)
    #expect(Fixtures.order(rig.queue.trip) == ["a", "c"])
  }

  @Test func anAddedStopShowsAtOnceAndTakesTheNameTheServerGivesIt() async throws {
    let rig = rig()
    await rig.server.saves.hold()
    rig.queue.add(Fixtures.stop("X"), dayID: "d1", afterStopID: "a")
    let shown = Fixtures.order(rig.queue.trip)
    #expect(shown.count == 4)
    #expect(shown[0] == "a")
    #expect(ReorderQueue.isBeingAdded(shown[1]))
    #expect(rig.queue.trip.days[0].stops.map(\.orderIndex) == [0, 1, 2, 3])

    // Until the server names it, it cannot be dragged, moved or removed.
    rig.queue.drop(stopID: shown[1], toIndex: 0, dayID: "d1")
    rig.queue.remove(stopID: shown[1])
    #expect(Fixtures.order(rig.queue.trip) == shown)

    await rig.server.saves.open()
    #expect(await settled(rig.queue))
    // Sent without the id it was shown under.
    #expect(await rig.server.saveCalls == ["add:X()->d1@a:v1"])
    #expect(Fixtures.order(rig.queue.trip) == ["a", "x", "b", "c"])
    #expect(rig.queue.server.version == 2)
  }

  @Test func anAddThatFailsLeavesTheDayAsItWasAndSaysSo() async {
    let rig = rig()
    await rig.server.failNextSaves([down])
    rig.queue.add(Fixtures.stop("X"), dayID: "d1")
    rig.queue.add(Fixtures.stop("Y"), dayID: "nope")
    #expect(await settled(rig.queue))
    #expect(Fixtures.order(rig.queue.trip) == ["a", "b", "c"])
    #expect(rig.queue.notice == ReorderQueue.addFailedNotice)
    #expect(await rig.server.saveCalls.count == 1)
  }

  @Test func anAddReplaysAtTheEndWhenTheStopItFollowedIsGone() {
    let trip = Fixtures.trip(stops: ["a", "c"])
    let stop = Fixtures.stop("X")
    #expect(
      ReorderQueue.replayed(.add(dayID: "d1", stop: stop, afterStopID: "b"), on: trip) == .send(.add(dayID: "d1", stop: stop, afterStopID: nil))
    )
    #expect(
      ReorderQueue.replayed(.add(dayID: "d1", stop: stop, afterStopID: "a"), on: trip) == .send(.add(dayID: "d1", stop: stop, afterStopID: "a"))
    )
    #expect(ReorderQueue.replayed(.add(dayID: "gone", stop: stop, afterStopID: nil), on: trip) == .impossible)
  }

  // MARK: Who can edit

  @Test func onlyTheOwnerReorders() async {
    var trip = Fixtures.trip(stops: ["a", "b", "c"])
    trip.owner.id = "someone-else"
    trip.viewerRole = .coPlanner
    let rig = rig(trip)
    #expect(!rig.queue.canEdit)

    rig.queue.drop(stopID: "a", toIndex: 2, dayID: "d1")
    rig.queue.move(stopID: "a", toDayID: "d1", toIndex: 0)
    rig.queue.remove(stopID: "a")
    rig.queue.add(Fixtures.stop("X"), dayID: "d1")
    #expect(Fixtures.order(rig.queue.trip) == ["a", "b", "c"])
    #expect(!rig.queue.hasUnsaved)
    await rig.queue.flush()
    #expect(await rig.server.log.isEmpty)
  }
}
