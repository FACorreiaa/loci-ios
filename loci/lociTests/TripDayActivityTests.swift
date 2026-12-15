import Foundation
import LociConnectProto
import SwiftProtobuf
import Testing

@testable import loci

struct TripDayActivityTests {
  @Test func liveActivityTextIsSharedWithTheWidget() {
    var state = TripDayAttributes.ContentState(
      phase: .atStop, currentIndex: 1, currentName: "Pantheon", slotEnd: Date(), nextName: "Piazza Navona", nextDistanceMeters: 1234, stopsDone: 1
    )
    // The decimal mark follows the device locale ("1.2" or "1,2").
    #expect(state.nextText == "Next: Piazza Navona · " + 1.2.formatted(.number.precision(.fractionLength(1))) + " km")
    #expect(state.progressText(of: 5) == "1/5")
    state.nextDistanceMeters = 40
    #expect(state.nextText == "Next: Piazza Navona · 40 m")
    state.nextDistanceMeters = nil
    #expect(state.nextText == "Next: Piazza Navona")
    state.nextName = nil
    #expect(state.nextText == nil)
  }

  private func slot(_ i: Int, _ name: String, start: Date, minutes: Int, next: Double? = nil) -> TimelineSlot {
    var stop = Loci_Trip_TripStop()
    stop.id = name
    stop.name = name
    return TimelineSlot(
      stop: stop, index: i, start: start, end: start.addingTimeInterval(TimeInterval(minutes * 60)), coordinate: nil, distanceToNextMeters: next
    )
  }

  @Test func aStopWithOnlyItsOwnPinGetsAFence() {
    var pasted = Loci_Trip_TripStop()
    pasted.id = "s1"
    pasted.name = "Bar Cugat"
    pasted.latitude = 41.4
    pasted.longitude = 2.17
    let slot = TimelineSlot(
      stop: pasted, index: 0, start: .now, end: .now, coordinate: DayTimeline.coordinate(of: pasted), distanceToNextMeters: nil
    )
    let fences = TripDayActivityController.fenceable([slot])
    #expect(fences.map(\.latitude) == [41.4] && fences.map(\.longitude) == [2.17])
    // Two pasted places must not share one fence.
    #expect(fences.first?.stableID == DayTimeline.place(of: pasted)?.stableID && fences.first?.stableID != "||")
  }

  @Test func stateFollowsTheScheduleAndTheManualOverride() {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    let slots = [
      slot(0, "A", start: t0.addingTimeInterval(600), minutes: 60, next: 500), slot(1, "B", start: t0.addingTimeInterval(4500), minutes: 60),
    ]
    let before = TripDayActivityController.state(slots: slots, manualIndex: nil, startedAt: t0, now: t0)
    #expect(before.0.phase == .beforeFirst && before.0.currentName == "A" && !before.shouldEnd)
    let during = TripDayActivityController.state(slots: slots, manualIndex: nil, startedAt: t0, now: t0.addingTimeInterval(1200))
    #expect(during.0.phase == .atStop && during.0.currentIndex == 0 && during.0.nextName == "B" && during.0.nextDistanceMeters == 500)
    let between = TripDayActivityController.state(slots: slots, manualIndex: nil, startedAt: t0, now: t0.addingTimeInterval(4300))
    #expect(between.0.phase == .between && between.0.stopsDone == 1)
    let manual = TripDayActivityController.state(slots: slots, manualIndex: 1, startedAt: t0, now: t0.addingTimeInterval(1200))
    #expect(manual.0.currentIndex == 1 && manual.0.phase == .atStop)
  }

  @Test func endsAfterTheLastSlotOrTwelveHours() {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    let slots = [slot(0, "A", start: t0, minutes: 60)]
    #expect(!TripDayActivityController.state(slots: slots, manualIndex: nil, startedAt: t0, now: t0.addingTimeInterval(80 * 60)).shouldEnd)
    let late = TripDayActivityController.state(slots: slots, manualIndex: nil, startedAt: t0, now: t0.addingTimeInterval(91 * 60))
    #expect(late.shouldEnd && late.0.phase == .done)
    let longDay = [slot(0, "A", start: t0, minutes: 240), slot(1, "B", start: t0.addingTimeInterval(13 * 3600), minutes: 60)]
    #expect(TripDayActivityController.state(slots: longDay, manualIndex: nil, startedAt: t0, now: t0.addingTimeInterval(12 * 3600 + 1)).shouldEnd)
  }

  @Test func stopsWithoutCoordinatesStillRunOnTheSchedule() {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    let slots = [slot(0, "A", start: t0, minutes: 60), slot(1, "B", start: t0.addingTimeInterval(4500), minutes: 60)]
    let state = TripDayActivityController.state(slots: slots, manualIndex: nil, startedAt: t0, now: t0.addingTimeInterval(60)).0
    #expect(state.phase == .atStop && state.nextName == "B" && state.nextDistanceMeters == nil)
    #expect(TripDayActivityController.fenceable(slots).isEmpty)
  }

  /// A reminder names the stop it is for; a late tap must not skip past it.
  @Test func reminderIndexNeverSkipsAStop() {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    let slots = [
      slot(0, "A", start: t0, minutes: 60), slot(1, "B", start: t0.addingTimeInterval(4500), minutes: 60),
      slot(2, "C", start: t0.addingTimeInterval(9000), minutes: 60),
    ]
    // The schedule is already on C when the reminder for B is tapped: stay on C.
    let late = TripDayActivityController.manualIndex(afterReminderFor: 1, current: nil, slots: slots, now: t0.addingTimeInterval(9100))
    #expect(TripDayActivityController.effectiveIndex(slots: slots, manualIndex: late, now: t0.addingTimeInterval(9100)) == 2)
    // Tapped on time: B.
    let onTime = TripDayActivityController.manualIndex(afterReminderFor: 1, current: nil, slots: slots, now: t0.addingTimeInterval(3700))
    #expect(onTime == 1)
  }

  /// A relaunch keeps the running record until the trip is in the cache again.
  @Test func runningRecordSurvivesAnEmptyTripList() {
    let raw = "trip-1|day-1|1800000000"
    #expect(TripDayActivityController.RunningRecord(raw: raw)?.dayId == "day-1")
    #expect(TripDayActivityController.RunningRecord(raw: "broken") == nil)
  }

  // MARK: - Reload after a trip write (Fix my day)

  private var utc: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
    return calendar
  }

  private func stop(_ id: String, skipped: Bool = false, lat: Double = 38.70) -> Loci_Trip_TripStop {
    var stop = Loci_Trip_TripStop()
    stop.id = id
    stop.name = id
    stop.poi.latitude = lat
    stop.poi.longitude = -9.14
    if skipped { stop.status = .skipped }
    return stop
  }

  /// A dated day (no date, no slots), read in UTC.
  private func day(_ stops: [Loci_Trip_TripStop], id: String = "d1") throws -> Loci_Trip_TripDay {
    var day = Loci_Trip_TripDay()
    day.id = id
    day.date = Google_Protobuf_Timestamp(date: try #require(utc.date(from: DateComponents(year: 2026, month: 10, day: 8))))
    day.stops = stops
    return day
  }

  private func trip(_ days: [Loci_Trip_TripDay], id: String = "t1") -> Loci_Trip_TripDraft {
    var trip = Loci_Trip_TripDraft()
    trip.id = id
    trip.days = days
    return trip
  }

  /// a, b, c, d an hour apart, fifty minutes each.
  private var abcd: [TimelineSlot] {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    return ["a", "b", "c", "d"].enumerated().map { index, name in
      slot(index, name, start: t0.addingTimeInterval(TimeInterval(index * 3600)), minutes: 50)
    }
  }

  /// The same day with `gone` dropped, numbered densely, each stop keeping its time.
  private func without(_ gone: String) -> [TimelineSlot] {
    abcd.filter { $0.stop.id != gone }.enumerated().map { index, old in
      slot(index, old.stop.id, start: old.start, minutes: 50)
    }
  }

  @Test func activeSlotsDropSkippedStopsAndNumberDensely() throws {
    let slots = DayTimeline.activeSlots(day: try day([stop("a"), stop("b", skipped: true), stop("c")]), legs: [], calendar: utc)
    #expect(slots.map(\.stop.id) == ["a", "c"])
    #expect(slots.map(\.index) == [0, 1])
  }

  /// I12: the skipped stop's time is not held, and the distance runs to the stop after it.
  @Test func anUntimedStopAfterASkippedOneMovesUp() throws {
    let day = try day([stop("a", lat: 38.70), stop("b", skipped: true, lat: 38.701), stop("c", lat: 38.80)])
    let slots = DayTimeline.activeSlots(day: day, legs: [], calendar: utc)
    #expect(slots.count == 2)
    let buffer = TimeInterval(CalendarSchedule.bufferMinutes * 60)
    #expect(slots.last?.start == slots.first.map { $0.end.addingTimeInterval(buffer) })
    #expect((slots.first?.distanceToNextMeters ?? 0) > 5000)  // a to c, not a to b
  }

  @Test func aDayWithEveryStopSkippedHasNoSlots() throws {
    let day = try day([stop("a", skipped: true), stop("b", skipped: true)])
    #expect(DayTimeline.activeSlots(day: day, legs: [], calendar: utc).isEmpty)
  }

  @Test func reloadKeepsTheCurrentStop() {
    #expect(TripDayActivityController.remapManualIndex(2, from: abcd, to: without("b")) == 1)
  }

  @Test func aSkippedCurrentStopMovesToTheNextByTime() {
    #expect(TripDayActivityController.remapManualIndex(1, from: abcd, to: without("b")) == 1)
  }

  @Test func theLastStopSkippedRunsPastTheEnd() {
    let new = without("d")
    let manual = TripDayActivityController.remapManualIndex(3, from: abcd, to: new)
    #expect(manual == new.count)
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    #expect(TripDayActivityController.state(slots: new, manualIndex: manual, startedAt: t0, now: t0.addingTimeInterval(60)).shouldEnd)
    // Next tapped past the last stop already: still past the end.
    #expect(TripDayActivityController.remapManualIndex(abcd.count, from: abcd, to: new) == new.count)
  }

  @Test func noOverrideStaysOnTheSchedule() {
    #expect(TripDayActivityController.remapManualIndex(nil, from: abcd, to: without("b")) == nil)
  }

  @Test func aReminderScheduledBeforeASkipStillNamesItsStop() {
    let new = without("b")
    #expect(TripDayActivityController.reminderSlot(index: 3, stopID: "d", in: new) == 2)
    #expect(TripDayActivityController.reminderSlot(index: 1, stopID: "b", in: new) == nil)
    #expect(TripDayActivityController.reminderSlot(index: 1, stopID: nil, in: new) == 1)  // an older build's reminder
  }

  @Test func progressCountsTheRebuiltSlots() {
    let slots = without("b")
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    let state = TripDayActivityController.state(slots: slots, manualIndex: nil, startedAt: t0, now: t0.addingTimeInterval(60)).0
    #expect(state.stopTotal == 3)
    #expect(state.progressText(of: 5).hasSuffix("/3"))
  }

  /// The JSON an activity started by the previous build holds: no `stopTotal`.
  @Test func anOlderStateWithoutATotalDecodes() throws {
    let json = Data(
      #"{"phase":"at_stop","currentIndex":1,"currentName":"Pantheon","slotEnd":0,"nextName":"Piazza Navona","stopsDone":1}"#.utf8
    )
    let state = try JSONDecoder().decode(TripDayAttributes.ContentState.self, from: json)
    #expect(state.stopTotal == nil && state.currentName == "Pantheon")
    #expect(state.progressText(of: 5).hasSuffix("/5"))
  }

  @Test func runningAttributesStillDecode() throws {
    let json = Data(#"{"tripId":"t1","dayId":"d1","cityName":"Lisbon","stopCount":5,"startedAt":0}"#.utf8)
    let attributes = try JSONDecoder().decode(TripDayAttributes.self, from: json)
    #expect(attributes.tripId == "t1" && attributes.dayId == "d1" && attributes.cityName == "Lisbon")
    #expect(attributes.stopCount == 5 && attributes.startedAt == Date(timeIntervalSinceReferenceDate: 0))
  }

  @Test func aStateRoundTripsWithItsTotal() throws {
    let state = TripDayAttributes.ContentState(phase: .atStop, currentIndex: 0, currentName: "A", slotEnd: Date(), stopsDone: 0, stopTotal: 3)
    let decoded = try JSONDecoder().decode(TripDayAttributes.ContentState.self, from: try JSONEncoder().encode(state))
    #expect(decoded.stopTotal == 3 && decoded == state)
  }

  /// I11: a day gone from the trip ends without reporting a walk; a day with every stop skipped reports one.
  @Test func reloadDecidesFromTheTripAsItIsNow() throws {
    let full = try day([stop("a"), stop("b"), stop("c")])
    let slots = DayTimeline.activeSlots(day: full, legs: [], calendar: utc)
    func step(_ trip: Loci_Trip_TripDraft, manual: Int? = nil) -> TripDayActivityController.ReloadStep {
      TripDayActivityController.reloadStep(tripId: "t1", dayId: "d1", slots: slots, manualIndex: manual, trip: trip, calendar: utc)
    }
    #expect(step(trip([full], id: "t2")) == .ignore)
    #expect(step(trip([try day([stop("a")], id: "d2")])) == .end(reportsWalk: false))
    #expect(step(trip([try day([stop("a", skipped: true), stop("b", skipped: true), stop("c", skipped: true)])])) == .end(reportsWalk: true))
    #expect(step(trip([full])) == .unchanged)
    let skipped = try day([stop("a"), stop("b", skipped: true), stop("c")])
    let rebuilt = DayTimeline.activeSlots(day: skipped, legs: [], calendar: utc)
    #expect(step(trip([skipped]), manual: 2) == .apply(slots: rebuilt, manualIndex: 1))
  }

  /// Final review 1: a relaunch that raced an adopt with no slots left must end the day, not trap on `slots[0]`.
  @Test func aDayWithNoSlotsEndsInsteadOfTrapping() {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    let (state, shouldEnd) = TripDayActivityController.state(slots: [], manualIndex: nil, startedAt: t0, now: t0.addingTimeInterval(60))
    #expect(shouldEnd && state.phase == .done)
    #expect(state.stopsDone == 0 && state.stopTotal == 0)
    #expect(TripDayActivityController.state(slots: [], manualIndex: 0, startedAt: t0, now: t0).shouldEnd)
  }

  /// Final review 2: an older build's reminder has only its index, which a skip may have put past the end.
  @Test func anOlderBuildsReminderNeverPointsPastTheEnd() {
    #expect(TripDayActivityController.reminderSlot(index: 3, stopID: nil, in: without("b")) == 2)
    #expect(TripDayActivityController.reminderSlot(index: 1, stopID: nil, in: []) == nil)
  }

  /// Final review 1 and 9: a relaunch decides before anything runs; a day gone from the trip ends without a walk.
  @Test func aRelaunchDecidesFromTheTripAsItIsNow() throws {
    let record = TripDayActivityController.RunningRecord(tripId: "t1", dayId: "d1", startedAt: Date(timeIntervalSince1970: 0))
    func step(_ trips: [Loci_Trip_TripDraft]) -> TripDayActivityController.AdoptStep {
      TripDayActivityController.adoptStep(record: record, trips: trips, calendar: utc)
    }
    let full = try day([stop("a"), stop("b")])
    #expect(step([]) == .wait)
    #expect(step([trip([full], id: "t2")]) == .wait)
    #expect(step([trip([try day([stop("a")], id: "d2")])]) == .end(reportsWalk: false))
    #expect(step([trip([try day([stop("a", skipped: true), stop("b", skipped: true)])])]) == .end(reportsWalk: true))
    var named = trip([full])
    named.cityName = "Lisbon"
    let slots = DayTimeline.activeSlots(day: full, legs: [], calendar: utc)
    #expect(step([named]) == .adopt(slots: slots, cityName: "Lisbon"))
    // The cached list may hold an older copy than the single trip: the newest decides.
    var stale = trip([try day([stop("a")], id: "d2")])
    stale.version = 1
    named.version = 2
    #expect(step([stale, named]) == .adopt(slots: slots, cityName: "Lisbon"))
  }

  /// Final review 8: a reload that awaited while another write moved the day stops there.
  @MainActor @Test func aReloadStopsOnceAnotherWriteMovedTheDay() {
    let running = TripDayActivityController.Running(
      tripId: "t1", dayId: "d1", cityName: "Lisbon", startedAt: Date(timeIntervalSince1970: 0), slots: without("b")
    )
    #expect(TripDayActivityController.isSameRun(running, dayId: "d1", slots: without("b")))
    #expect(!TripDayActivityController.isSameRun(running, dayId: "d1", slots: without("c")))
    #expect(!TripDayActivityController.isSameRun(running, dayId: "d2", slots: without("b")))
    #expect(!TripDayActivityController.isSameRun(nil, dayId: "d1", slots: without("b")))
  }

  @Test func endReportsAWalkOnlyWhenAsked() {
    let walked = TripDayAttributes.ContentState(phase: .atStop, currentIndex: 2, currentName: "C", slotEnd: Date(), stopsDone: 2)
    #expect(TripDayActivityController.walkedStops(walked, reportsWalk: true) == 2)
    #expect(TripDayActivityController.walkedStops(walked, reportsWalk: false) == nil)
    var none = walked
    none.stopsDone = 0
    #expect(TripDayActivityController.walkedStops(none, reportsWalk: true) == nil)
    #expect(TripDayActivityController.walkedStops(nil, reportsWalk: true) == nil)
  }
}
