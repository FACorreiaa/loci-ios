import Foundation
import LociConnectProto
import Testing

@testable import loci

@MainActor struct FixDayModelTests {
  static func change(
    _ kind: Loci_Trip_FixChangeKind, stop: String, why: String, newStop: String = "", unverified: Bool = false
  ) -> Loci_Trip_FixChange {
    var change = Loci_Trip_FixChange()
    change.kind = kind
    change.stopID = stop
    change.why = why
    change.newStopID = newStop
    change.hoursUnverified = unverified
    return change
  }

  static func response(
    prior: Int64 = 4,
    applied: Int64 = 5,
    changes: [Loci_Trip_FixChange] = [],
    summary: String = "Fixed.",
    nothingToDo: Bool = false,
    finish: Loci_Trip_DayFinish? = nil
  ) -> Loci_Trip_FixDayResponse {
    var response = Loci_Trip_FixDayResponse()
    response.trip = TripEvents.trip(version: applied, stops: [("a", "A", 1), ("b", "B", 1), ("c2", "C2", 2)])
    response.changes = changes
    response.summary = summary
    response.priorVersion = prior
    response.appliedVersion = applied
    response.nothingToDo = nothingToDo
    if let finish { response.finish = finish }
    return response
  }

  @Test func anAppliedFixMapsWhyLinesAddedAndChanged() {
    let changes = [
      Self.change(.skipped, stop: "b", why: "B closes at 17:00."),
      Self.change(.replaced, stop: "c", why: "…", newStop: "c2", unverified: true),
    ]
    let model = TripEditModel(fix: Self.response(changes: changes), tripID: "t1", dayID: "t1-d1", key: "k")
    #expect(model.state == .applied)
    #expect(model.isFix)
    #expect(model.fixLines.map(\.why) == ["B closes at 17:00.", "…"])
    #expect(model.fixLines[1].hoursUnverified && !model.fixLines[0].hoursUnverified)
    #expect(model.fixLines.map(\.id) == ["b:\(Loci_Trip_FixChangeKind.skipped.rawValue)", "c:\(Loci_Trip_FixChangeKind.replaced.rawValue)"])
    #expect(model.added.map(\.id) == ["c2"])
    #expect(model.changed.map(\.id) == ["b"])
    #expect(model.finishDayNumber == 1)
  }

  @Test func nothingToDoKeepsTheServerSummary() {
    let response = Self.response(prior: 4, applied: 5, summary: "You're on time. Nothing to fix.", nothingToDo: true)
    let model = TripEditModel(fix: response, tripID: "t1", dayID: "t1-d1", key: "k")
    #expect(model.state == .unchanged)
    #expect(model.summary == "You're on time. Nothing to fix.")
    #expect(model.isFix)
  }

  @Test func aReplayWithNoChangesIsStillAnAppliedFix() {
    let model = TripEditModel(fix: Self.response(), tripID: "t1", dayID: "t1-d1", key: "k")
    #expect(model.state == .applied && model.fixLines.isEmpty && model.isFix)
    let same = TripEditModel(fix: Self.response(prior: 5, applied: 5), tripID: "t1", dayID: "t1-d1", key: "k")
    #expect(same.state == .unchanged)
  }

  @Test func aChatPayloadWithChangesIsAFix() {
    let trip = TripEvents.trip(version: 4, stops: [("a", "A", 1), ("b", "B", 2)])
    var payload = TripEvents.payload(prior: 3, applied: 4, summary: "Done.", changed: ["b"], trip: trip)
    #expect(!TripEditModel(payload, message: "", key: "k").isFix)
    payload.changes = [Self.change(.skipped, stop: "b", why: "Closed.")]
    let model = TripEditModel(payload, message: "", key: "k")
    #expect(model.isFix && model.fixLines.map(\.why) == ["Closed."] && model.finish == nil)
    #expect(model.finishDayNumber == 2)
  }

  @Test func aChatPayloadFinishDayFollowsTheWebRule() {
    let trip = TripEvents.trip(version: 4, stops: [("a", "A", 1), ("b", "B", 2), ("c", "C", 3)])
    var payload = TripEvents.payload(prior: 3, applied: 4, trip: trip)
    payload.finish = Loci_Trip_DayFinish()
    // Moved and replaced changes are skipped: the first other change decides.
    payload.changes = [
      Self.change(.movedDay, stop: "a", why: "x"),
      Self.change(.replaced, stop: "b", why: "y", newStop: "b"),
      Self.change(.skipped, stop: "c", why: "z"),
    ]
    let model = TripEditModel(payload, message: "", key: "k")
    #expect(model.isFix && model.finish != nil)
    #expect(model.finishDayNumber == 3)
    // Only moved or replaced: no day.
    payload.changes = [Self.change(.movedDay, stop: "a", why: "x")]
    #expect(TripEditModel(payload, message: "", key: "k").finishDayNumber == nil)
    // A finish alone is a fix with no day.
    payload.changes = []
    let bare = TripEditModel(payload, message: "", key: "k")
    #expect(bare.isFix && bare.finishDayNumber == nil)
  }

  @Test func theFixCopyIsTheDesignsWords() {
    #expect(TripEditCopy.dayFinished(2) == "Day 2 finished")
    #expect(TripEditCopy.fixUndoStale == "This trip has changed since. Re-open the skipped stops on the day, or use History to go back.")
    #expect(TripEditCopy.fixNotToday == "Fix my day only works on today's plan.")
    #expect(TripEditCopy.fixFailed == "Couldn't fix the day. Nothing was changed.")
    #expect(TripEditCopy.fixWorking == "Fixing your day…")
  }

  @Test func aFixCardThatGoesStaleSaysHowToReopen() {
    let response = Self.response(changes: [Self.change(.skipped, stop: "b", why: "Closed.")])
    let model = TripEditModel(fix: response, tripID: "t1", dayID: "t1-d1", key: "k")
    let layout = TripEditCardLayout(model, undo: .stale, searchedInstead: false, offersSearch: false)
    #expect(layout.lines.contains(TripEditCopy.fixUndoStale))
    #expect(!layout.lines.contains(TripEditCopy.undoStale))
    // A plain edit keeps the old line.
    let payload = TripEvents.payload(prior: 3, applied: 4, summary: "x", trip: TripEvents.trip(version: 4))
    let plain = TripEditModel(payload, message: "", key: "k")
    let plainLayout = TripEditCardLayout(plain, undo: .stale, searchedInstead: false, offersSearch: false)
    #expect(plainLayout.lines.contains(TripEditCopy.undoStale))
  }

  @Test func theFinishLabelOnlyNamesADayThatFinished() {
    func finish(points: Int32, done: Bool) -> Loci_Trip_DayFinish {
      var finish = Loci_Trip_DayFinish()
      finish.pointsAwarded = points
      finish.dayFinished = done
      return finish
    }
    #expect(TripEditCopy.finishLabel(finish(points: 10, done: true), day: 2) == "Day 2 finished")
    #expect(TripEditCopy.finishLabel(finish(points: 10, done: true), day: nil) == TripEditCopy.fixSection)
    #expect(TripEditCopy.finishLabel(finish(points: 10, done: false), day: 2) == TripEditCopy.fixSection)
    #expect(TripEditCopy.finishLabel(finish(points: 0, done: true), day: 2) == "Day 2 finished")
  }
}
