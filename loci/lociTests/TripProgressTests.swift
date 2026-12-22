import Foundation
import LociConnectProto
import SwiftProtobuf
import Testing

@testable import loci

/// Trip progress: the counts from a trip's stop marks and the words for them
/// (web: lib/trips/progress.ts). UTC and a fixed `now`, so no machine zone or
/// locale reaches an expectation.
nonisolated struct TripProgressTests {
  let utc = TimeZone(identifier: "UTC") ?? .gmt
  let now = date(2026, 6, 1, 12)
  let mar3 = date(2026, 3, 3, 10)
  let mar9 = date(2026, 3, 9, 10)
  let mar3Last = date(2025, 3, 3, 10)
  let apr12 = date(2026, 4, 12, 9)
  let sep3 = date(2026, 9, 3, 9)

  static func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int) -> Date {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour)) ?? .distantPast
  }

  // MARK: Builders

  func stop(
    _ id: String, _ status: Loci_Trip_TripStopStatus = .open, at: Date? = nil, history: Bool = false
  ) -> Loci_Trip_TripStop {
    var stop = LiveDayFixtures.stop(id, status: status)
    if let at { stop.statusAt = Google_Protobuf_Timestamp(date: at) }
    stop.fromHistory = history
    return stop
  }

  func trip(
    _ days: [Loci_Trip_TripDay], finished: Date? = nil, visits: Int32 = 0
  ) -> Loci_Trip_TripDraft {
    var trip = LiveDayFixtures.trip(days)
    if let finished { trip.finishedAt = Google_Protobuf_Timestamp(date: finished) }
    trip.walkVisits = visits
    return trip
  }

  /// d1: s1 done 3 Mar (walked), s2 done 9 Mar from history, s3 skipped; d2: s4 open.
  var mixed: Loci_Trip_TripDraft {
    let first = [stop("s1", .done, at: mar3), stop("s2", .done, at: mar9, history: true), stop("s3", .skipped)]
    return trip([
      LiveDayFixtures.day("d1", first),
      LiveDayFixtures.day("d2", [stop("s4")], number: 2),
    ])
  }

  func allDone(finished: Date?) -> Loci_Trip_TripDraft {
    let days = [
      LiveDayFixtures.day("d1", [stop("a", .done, at: mar3), stop("b", .done, at: apr12)]),
      LiveDayFixtures.day("d2", [stop("c", .done, at: mar9)], number: 2),
    ]
    return trip(days, finished: finished)
  }

  /// A finished trip with `open` and `skipped` leftovers.
  func finishedTrip(open: Int = 0, skipped: Int = 0, visits: Int32 = 1) -> Loci_Trip_TripDraft {
    var stops = [stop("done", .done, at: mar3)]
    stops += (0..<open).map { stop("o\($0)") }
    stops += (0..<skipped).map { stop("k\($0)", .skipped) }
    return trip([LiveDayFixtures.day("d1", stops)], finished: mar3, visits: visits)
  }

  func stamp(_ trip: Loci_Trip_TripDraft) -> TripStamp? {
    TripProgressText.stamp(trip, TripProgress(trip), now: now, timeZone: utc)
  }

  func note(
    _ stop: Loci_Trip_TripStop, _ shown: LiveStopStatus, seenAt: Date?? = nil, owner: Bool
  ) -> String? {
    TripProgressText.stopNote(stop, shown: shown, seenAt: seenAt, isOwner: owner, timeZone: utc)
  }

  // MARK: Counts

  @Test func countsSeenOpenAndSkippedAndTheLastRealWalk() {
    let p = TripProgress(mixed)
    #expect((p.total, p.seen, p.open, p.skipped, p.left, p.walked) == (4, 2, 1, 1, 2, 1))
    #expect(p.lastWalkedAt == mar3)
    #expect(!p.everyStop)
  }

  @Test func aShownTickCountsOverTheTrips() {
    #expect(TripProgress(mixed, statusOf: { $0 == "s4" ? .done : nil }).seen == 3)
    #expect(TripProgress(mixed, statusOf: { $0 == "s1" ? .open : nil }).seen == 1)
  }

  @Test func everyStopNeedsAFinishAndEveryStopDone() {
    #expect(!TripProgress(allDone(finished: nil)).everyStop)
    let p = TripProgress(allDone(finished: mar9))
    #expect(p.everyStop)
    #expect(p.everyStopAt == apr12)
    #expect(!TripProgress(trip([], finished: mar3)).everyStop)
  }

  // MARK: Words

  @Test func datesAreEnGBAndCarryAnotherYear() {
    #expect(TripProgressText.stampDate(mar3, now: now, timeZone: utc) == "3 Mar")
    #expect(TripProgressText.stampDate(mar3Last, now: now, timeZone: utc) == "3 Mar 2025")
    // The month's spelling follows the device's ICU ("Sep" or "Sept"); the web prints "Sept".
    #expect(TripProgressText.stampDate(sep3, now: now, timeZone: utc).hasPrefix("3 Sep"))
    let been = TripProgressText.beenHere(sep3, timeZone: utc)
    #expect(been == "Been here · Sep 2026" || been == "Been here · Sept 2026")
    #expect(TripProgressText.beenHere(nil, timeZone: utc) == "Been here")
  }

  @Test func theCardLine() {
    let noTicks = trip([LiveDayFixtures.day("d1", [stop("a"), stop("b")])])
    #expect(TripProgressText.cardLine(noTicks, now: now, timeZone: utc) == nil)
    let stops = (1...12).map { stop("s\($0)", $0 <= 7 ? .done : .open, at: mar3) }
    let sevenOfTwelve = trip([LiveDayFixtures.day("d1", stops)])
    #expect(TripProgressText.cardLine(sevenOfTwelve, now: now, timeZone: utc) == "7 of 12 seen")
    #expect(TripProgressText.cardLine(finishedTrip(skipped: 2), now: now, timeZone: utc) == "Finished 3 Mar")
    #expect(TripProgressText.cardLine(allDone(finished: mar9), now: now, timeZone: utc) == "Every stop")
  }

  @Test func theProgressLine() {
    #expect(TripProgressText.progressLine(TripProgress(mixed), now: now, timeZone: utc) == "2 of 4 seen · last walked 3 Mar")
    let historyOnly = trip([LiveDayFixtures.day("d1", [stop("a", .done, at: mar9, history: true), stop("b")])])
    #expect(TripProgressText.progressLine(TripProgress(historyOnly), now: now, timeZone: utc) == "1 of 2 seen")
    let none = trip([LiveDayFixtures.day("d1", [stop("a")])])
    #expect(TripProgressText.progressLine(TripProgress(none), now: now, timeZone: utc) == nil)
  }

  @Test func theStampAndItsTail() {
    #expect(
      stamp(finishedTrip(skipped: 3, visits: 2)) == TripStamp(text: "Finished 3 Mar · over 2 visits", tail: "3 left"))
    #expect(stamp(finishedTrip(open: 1)) == TripStamp(text: "Finished 3 Mar", tail: "1 new stop"))
    #expect(stamp(finishedTrip(open: 2, skipped: 1))?.tail == "2 new stops")
    #expect(
      stamp(allDone(finished: mar9).withVisits(3))
        == TripStamp(text: "Every stop · 12 Apr · over 3 visits", tail: nil))
    #expect(stamp(mixed) == nil)
  }

  @Test func earnedHereJoinsTitleAndTierWithASpace() {
    var moment = Loci_Achievement_AchievementSummary()
    moment.title = "Unfinished Business"
    moment.kind = .moment
    var track = Loci_Achievement_AchievementSummary()
    track.title = "Trailhead"
    track.kind = .track
    track.tier = .silver
    #expect(TripProgressText.earnedLine([moment, track]) == "Earned here: Unfinished Business · Trailhead Silver")
    #expect(TripProgressText.earnedLine([]) == nil)
  }

  @Test func theRecapLineReadsAPlainDate() {
    #expect(
      TripProgressText.finishOnLine(finishedOn: "2026-03-03", visits: 2, everyStop: false, now: now)
        == "Finished 3 Mar · over 2 visits")
    #expect(TripProgressText.finishOnLine(finishedOn: "", visits: 0, everyStop: false, now: now) == nil)
    #expect(TripProgressText.finishOnLine(finishedOn: "3 Mar", visits: 0, everyStop: false, now: now) == nil)
  }

  // MARK: Days to stamp

  @Test func daysToStampOnlyWhenNothingIsOpenAndTheTripIsNotFinished() {
    let settled = trip([
      LiveDayFixtures.day("d1", [stop("a", .done), stop("b", .done)]),
      LiveDayFixtures.day("d2", [stop("c", .skipped)], number: 2),
      LiveDayFixtures.day("d3", [], number: 3),
    ])
    #expect(TripProgress.unstampedDays(settled) == ["d1", "d2"])
    #expect(TripProgress.unstampedDays(mixed).isEmpty)
    #expect(TripProgress.unstampedDays(allDone(finished: mar9)).isEmpty)
    #expect(TripProgress.unstampedDays(trip([LiveDayFixtures.day("d1", [])])).isEmpty)
  }

  @Test func aDayAlreadyStampedIsNotListed() {
    var day = LiveDayFixtures.day("d1", [stop("a", .done)])
    day.completedAt = Google_Protobuf_Timestamp(date: mar3)
    #expect(TripProgress.unstampedDays(trip([day])).isEmpty)
  }

  // MARK: What finishes a trip

  @Test func markingTheLastOpenStopsFinishesTheTrip() {
    let two = trip([
      LiveDayFixtures.day("d1", [stop("a"), stop("b", .done)]),
      LiveDayFixtures.day("d2", [stop("c")], number: 2),
      LiveDayFixtures.day("d3", [], number: 3),
    ])
    #expect(TripProgress.isFinished(two, byMarking: ["a", "c"]) { _ in nil })
    #expect(!TripProgress.isFinished(two, byMarking: ["a"]) { _ in nil })
    #expect(TripProgress.isFinished(two, byMarking: ["a"]) { $0 == "c" ? .done : nil })
  }

  @Test func aSkippedStopDoesNotHoldTheFinishBackButADaySkippedWholeDoes() {
    let left = trip([LiveDayFixtures.day("d1", [stop("a"), stop("b", .skipped)])])
    #expect(TripProgress.isFinished(left, byMarking: ["a"]) { _ in nil })
    let whole = trip([
      LiveDayFixtures.day("d1", [stop("a")]), LiveDayFixtures.day("d2", [stop("b", .skipped)], number: 2),
    ])
    #expect(!TripProgress.isFinished(whole, byMarking: ["a"]) { _ in nil })
  }

  @Test func aStampedDayCountsAsFinishedAndAFinishedTripIsNotFinishedAgain() {
    var stamped = LiveDayFixtures.day("d2", [stop("b")], number: 2)
    stamped.completedAt = Google_Protobuf_Timestamp(date: mar3)
    var some = trip([LiveDayFixtures.day("d1", [stop("a")]), stamped])
    #expect(TripProgress.isFinished(some, byMarking: ["a"]) { _ in nil })
    some.finishedAt = Google_Protobuf_Timestamp(date: mar9)
    #expect(!TripProgress.isFinished(some, byMarking: ["a"]) { _ in nil })
    #expect(!TripProgress.isFinished(trip([LiveDayFixtures.day("d1", [])]), byMarking: []) { _ in nil })
  }

  @Test func theDayOfAStop() {
    #expect(TripProgress.dayID(ofStop: "s4", in: mixed) == "d2")
    #expect(TripProgress.dayID(ofStop: "zz", in: mixed) == nil)
  }

  // MARK: A stop's note

  @Test func aStopsNote() {
    let history = stop("h", .done, history: true)
    #expect(note(history, .done, owner: true) == "Seen before")
    #expect(note(history, .done, owner: false) == "Walked")
    #expect(note(history, .open, owner: true) == nil)
    let open = stop("o")
    #expect(note(open, .open, seenAt: .some(mar3), owner: true) == "Been here · Mar 2026")
    #expect(note(open, .open, seenAt: .some(mar3), owner: false) == nil)
    #expect(note(open, .open, owner: true) == nil)
    let skipped = stop("k", .skipped)
    #expect(note(skipped, .skipped, seenAt: .some(nil), owner: true) == "Skipped · Been here")
    #expect(note(skipped, .skipped, owner: true) == "Skipped")
    #expect(note(skipped, .skipped, seenAt: .some(mar3), owner: false) == "Skipped")
    #expect(note(stop("w", .done), .done, owner: true) == "Walked")
  }

  @Test func theCopyReadsAsTheBriefSays() {
    #expect(TripProgressCopy.left(5) == "5 left")
    #expect(TripProgressCopy.leftIn(3, "Porto") == "3 left in Porto")
    #expect(TripProgressCopy.leftToSee("Lisbon") == "Left to see · Lisbon")
    #expect(TripProgressCopy.alreadySeen(3) == "You've already seen 3 of these places.")
    #expect(TripProgressCopy.markSeenButton(1) == "Mark it seen")
    #expect(TripProgressCopy.markSeenButton(3) == "Mark them seen")
    #expect(TripProgressCopy.markSeenSpoken(3) == "Mark 3 places you've already seen")
    #expect(TripProgressCopy.markSeenSpoken(1) == "Mark the place you've already seen")
    #expect(TripProgressCopy.markedSeen(3) == "3 marked seen")
    #expect(TripProgressCopy.everyStop("Lisbon") == "Every stop · Lisbon")
    #expect(TripProgressCopy.dayFinished(2) == "Day 2 finished")
    #expect(TripProgressCopy.newStops(1) == "1 new stop")
    #expect(TripProgressCopy.newStops(2) == "2 new stops")
  }
}

extension Loci_Trip_TripDraft {
  func withVisits(_ n: Int32) -> Self {
    var copy = self
    copy.walkVisits = n
    return copy
  }
}
