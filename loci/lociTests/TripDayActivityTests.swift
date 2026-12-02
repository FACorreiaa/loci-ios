import Foundation
import LociConnectProto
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
}
