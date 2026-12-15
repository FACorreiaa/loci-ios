@preconcurrency import ActivityKit
import CoreLocation
import Foundation
import LociConnectProto
import Observation
import UserNotifications

/// Runs one trip day as a Live Activity. The schedule (DayTimeline) decides
/// the current stop; a tap on Next or a geofence hit moves ahead of it until
/// the schedule catches up. Nothing here needs the server.
@Observable @MainActor final class TripDayActivityController {
  static let shared = TripDayActivityController()

  struct Running: Equatable {
    let tripId: String
    let dayId: String
    let cityName: String
    let startedAt: Date
    /// Rebuilt by `reload(trip:)` when the trip changes under a running day.
    var slots: [TimelineSlot]
  }

  /// "tripId|dayId|startedAt", what UserDefaults keeps across a relaunch.
  nonisolated struct RunningRecord: Equatable, Sendable {
    let tripId: String
    let dayId: String
    let startedAt: Date

    init(tripId: String, dayId: String, startedAt: Date) {
      self.tripId = tripId
      self.dayId = dayId
      self.startedAt = startedAt
    }

    init?(raw: String) {
      let parts = raw.split(separator: "|").map(String.init)
      guard parts.count == 3, let seconds = TimeInterval(parts[2]) else { return nil }
      self.init(tripId: parts[0], dayId: parts[1], startedAt: Date(timeIntervalSince1970: seconds))
    }

    var raw: String { "\(tripId)|\(dayId)|\(startedAt.timeIntervalSince1970)" }
  }

  nonisolated static let endAfterLast: TimeInterval = 30 * 60
  nonisolated static let maxDuration: TimeInterval = 12 * 3600
  nonisolated static let notificationCategory = "tripDay"
  private static let runningKey = "loci_trip_day_running"  // "tripId|dayId|startedAt"

  private(set) var running: Running?
  private(set) var manualIndex: Int?
  /// Why the last Start today did not take (the system refused the activity).
  private(set) var startError: String?
  private var activity: Activity<TripDayAttributes>?
  private let fences = POIProximityMonitor(name: POIProximityMonitor.tripDayName)

  var isRunning: Bool { running != nil }

  /// The trip of the day on the Lock Screen: the adopted one, or the one only
  /// recorded so far (after a relaunch, before the lists adopt it).
  var runningTripID: String? {
    running?.tripId ?? UserDefaults.standard.string(forKey: Self.runningKey).flatMap(RunningRecord.init(raw:))?.tripId
  }

  var liveActivitiesEnabled: Bool { ActivityAuthorizationInfo().areActivitiesEnabled }

  init() {
    fences.onArrive = { [weak self] identifier in
      Task { await self?.arrived(at: identifier) }
    }
  }

  func start(trip: Loci_Trip_TripDraft, day: Loci_Trip_TripDay, now: Date = Date()) async {
    await end()  // this one, and any left over from a relaunch
    let slots = Self.activeSlots(trip: trip, day: day)
    guard !slots.isEmpty else { return }
    let cityName = day.cityName.isEmpty ? trip.cityName : day.cityName
    let attributes = TripDayAttributes(tripId: trip.id, dayId: day.id, cityName: cityName, stopCount: slots.count, startedAt: now)
    let (state, _) = Self.state(slots: slots, manualIndex: nil, startedAt: now, now: now)
    // The day only counts as running once the system holds its activity;
    // otherwise Next/Done would drive nothing and the record would linger.
    do {
      activity = try Activity.request(attributes: attributes, content: ActivityContent(state: state, staleDate: state.slotEnd), pushType: nil)
      startError = nil
    } catch {
      startError = "Couldn't start the Live Activity for today. Try again in a moment."
      return
    }
    running = Running(tripId: trip.id, dayId: day.id, cityName: cityName, startedAt: now, slots: slots)
    manualIndex = nil
    UserDefaults.standard.set(RunningRecord(tripId: trip.id, dayId: day.id, startedAt: now).raw, forKey: Self.runningKey)
    await fences.arm(places: Self.fenceable(slots), from: slots.first?.coordinate)
    await scheduleReminders(slots)
  }

  /// Move to the next stop ahead of the schedule.
  func advance(now: Date = Date()) async {
    guard let running else { return }
    let current = Self.effectiveIndex(slots: running.slots, manualIndex: manualIndex, now: now)
    manualIndex = min(current + 1, running.slots.count)
    await refresh(now: now)
  }

  /// A reminder tap: move to the stop it named, never past it, and only for
  /// the day that is running. The stop is found by id where it is now (a skip
  /// may have moved it); a reminder for a stop since skipped moves nothing.
  func advance(toReminder index: Int, stopID: String? = nil, tripId: String, dayId: String, now: Date = Date()) async {
    guard let running, running.tripId == tripId, running.dayId == dayId else { return }
    guard let slot = Self.reminderSlot(index: index, stopID: stopID, in: running.slots) else { return }
    manualIndex = Self.manualIndex(afterReminderFor: slot, current: manualIndex, slots: running.slots, now: now)
    await refresh(now: now)
  }

  /// Recompute the activity from the clock; ends it when the day is over.
  func refresh(now: Date = Date()) async {
    guard let running else { return }
    let (state, shouldEnd) = Self.state(slots: running.slots, manualIndex: manualIndex, startedAt: running.startedAt, now: now)
    if shouldEnd {
      await end(final: state)
      return
    }
    if let activity {
      await activity.update(ActivityContent(state: state, staleDate: state.slotEnd))
    }
  }

  /// On scene active: pick the activity back up after a relaunch, then let
  /// the clock move it (or end it) — the schedule only drives it while the
  /// app runs.
  func refreshOrAdopt(now: Date = Date()) async {
    if running == nil { await adoptFromCache() }
    await refresh(now: now)
  }

  /// End this day's activity and any other trip-day activity the system
  /// still holds (a relaunch can leave one behind). `reportsWalk` is false
  /// when the day is gone from the trip: there is no day left to count.
  func end(final: TripDayAttributes.ContentState? = nil, reportsWalk: Bool = true) async {
    // A day with stops reached counts as walked (server: CompleteTripDay).
    let shown = final ?? Activity<TripDayAttributes>.activities.first?.content.state
    if let running, let stopsDone = Self.walkedStops(shown, reportsWalk: reportsWalk) {
      ProgressReporter.walked(tripID: running.tripId, dayID: running.dayId, stopsDone: stopsDone)
    }
    for live in Activity<TripDayAttributes>.activities {
      let last = final ?? live.content.state
      await live.end(ActivityContent(state: last, staleDate: nil), dismissalPolicy: .default)
    }
    activity = nil
    running = nil
    manualIndex = nil
    UserDefaults.standard.removeObject(forKey: Self.runningKey)
    await fences.disarm()
    UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: Self.reminderIDs)
  }

  /// Re-adopt an activity that survived a relaunch, from the trips given.
  /// The record is kept while the trip is not at hand (an empty or offline
  /// list). It goes when the system no longer holds the activity, and with the
  /// activity when the day is gone from the trip or has no stop left to run.
  func adoptIfRunning(trips: [Loci_Trip_TripDraft]) async {
    guard running == nil, let raw = UserDefaults.standard.string(forKey: Self.runningKey), let record = RunningRecord(raw: raw) else { return }
    guard let live = Activity<TripDayAttributes>.activities.first(where: { $0.attributes.dayId == record.dayId }) else {
      UserDefaults.standard.removeObject(forKey: Self.runningKey)
      return
    }
    switch Self.adoptStep(record: record, trips: trips) {
    case .wait:
      return
    case .end(let reportsWalk):
      // Decided before `running` is set, so a refresh racing these awaits finds no day to
      // drive. The record goes first, with no await before it, so an adopt racing this one
      // finds none and neither ends nor reports the day twice. `end` has no running day to
      // report a walk from: a day with every stop skipped while the app was away is reported
      // here; a day gone from the trip is not.
      UserDefaults.standard.removeObject(forKey: Self.runningKey)
      if let stopsDone = Self.walkedStops(live.content.state, reportsWalk: reportsWalk) {
        ProgressReporter.walked(tripID: record.tripId, dayID: record.dayId, stopsDone: stopsDone)
      }
      await end(reportsWalk: false)
    case let .adopt(slots, cityName):
      activity = live
      running = Running(tripId: record.tripId, dayId: record.dayId, cityName: cityName, startedAt: record.startedAt, slots: slots)
      await fences.arm(places: Self.fenceable(slots), from: slots.first?.coordinate)
      await refresh()
    }
  }

  /// The same, from the phone's cached trips, for a launch that does not
  /// visit the trips list (a reminder tap into the editor).
  private func adoptFromCache() async {
    guard let raw = UserDefaults.standard.string(forKey: Self.runningKey), let record = RunningRecord(raw: raw) else { return }
    var trips = await LocalCache.shared.get(Loci_Trip_ListTripsResponse.self, kind: .trips, id: "all")?.value.trips ?? []
    if let single = await LocalCache.shared.get(Loci_Trip_TripDraft.self, kind: .trip, id: record.tripId)?.value { trips.append(single) }
    await adoptIfRunning(trips: trips)
  }

  /// A fence around the next stop fired: the traveller got there early.
  private func arrived(at identifier: String) async {
    guard let running else { return }
    // Reaching a stop on the spot scores it (the server checks the fix).
    if let reached = running.slots.first(where: { DayTimeline.place(of: $0.stop)?.stableID == identifier }),
      let place = DayTimeline.place(of: reached.stop)
    {
      let visit = SpotVisit(
        poiID: place.id,
        poiName: reached.stop.name,
        cityName: running.cityName,
        latitude: place.latitude,
        longitude: place.longitude,
        tripID: running.tripId,
      )
      ProgressReporter.arrived(visit, location: CLLocationManager().location)
    }
    let index = Self.effectiveIndex(slots: running.slots, manualIndex: manualIndex, now: Date())
    guard let next = running.slots.first(where: { $0.index == index + 1 }), DayTimeline.place(of: next.stop)?.stableID == identifier else { return }
    await advance()
  }

  // MARK: - Pure

  /// The slot index the activity shows: the manual override while it is ahead
  /// of the schedule, else the schedule.
  nonisolated static func effectiveIndex(slots: [TimelineSlot], manualIndex: Int?, now: Date) -> Int {
    let scheduled = DayTimeline.current(slots, at: now)?.index ?? -1
    return max(scheduled, manualIndex ?? -1)
  }

  /// Where a reminder for slot `index` leaves the manual override: at that
  /// stop, unless the schedule or an earlier tap is already past it.
  nonisolated static func manualIndex(afterReminderFor index: Int, current: Int?, slots: [TimelineSlot], now: Date) -> Int? {
    let scheduled = DayTimeline.current(slots, at: now)?.index ?? -1
    return max(index, current ?? -1, scheduled)
  }

  nonisolated static func state(
    slots: [TimelineSlot], manualIndex: Int?, startedAt: Date, now: Date
  ) -> (TripDayAttributes.ContentState, shouldEnd: Bool) {
    let count = slots.count
    let index = effectiveIndex(slots: slots, manualIndex: manualIndex, now: now)
    let lastEnd = slots.last?.end ?? startedAt
    let expired = now > lastEnd.addingTimeInterval(endAfterLast) || now > startedAt.addingTimeInterval(maxDuration)
    // No slot at all (every stop skipped) is a finished day too: nothing below may index one.
    if slots.isEmpty || index >= count || expired {
      let last = slots.last
      let done = TripDayAttributes.ContentState(
        phase: .done, currentIndex: max(count - 1, 0), currentName: last?.stop.name ?? "", slotEnd: now, stopsDone: count, stopTotal: count
      )
      return (done, true)
    }
    if index < 0 {
      let first = slots[0]
      let waiting = TripDayAttributes.ContentState(
        phase: .beforeFirst,
        currentIndex: 0,
        currentName: first.stop.name,
        slotEnd: first.start,
        nextName: first.stop.name,
        stopsDone: 0,
        stopTotal: count
      )
      return (waiting, false)
    }
    let slot = slots[index]
    let next = DayTimeline.next(slots, after: slot)
    let between = now > slot.end && manualIndex == nil
    let state = TripDayAttributes.ContentState(
      phase: between ? .between : .atStop,
      currentIndex: index,
      currentName: slot.stop.name,
      slotEnd: between ? (next?.start ?? slot.end) : slot.end,
      nextName: next?.stop.name,
      nextDistanceMeters: slot.distanceToNextMeters,
      stopsDone: between ? index + 1 : index,
      stopTotal: count
    )
    return (state, false)
  }

  /// The stops a geofence can be put around.
  nonisolated static func fenceable(_ slots: [TimelineSlot]) -> [Loci_Poi_POIDetailedInfo] {
    slots.compactMap { DayTimeline.place(of: $0.stop) }
  }

  // MARK: - Reminders

  private static var reminderIDs: [String] { (0..<40).map { "trip-day-\($0)" } }

  /// "Time for <next stop>?" at the end of each slot; the tap advances.
  private func scheduleReminders(_ slots: [TimelineSlot]) async {
    let center = UNUserNotificationCenter.current()
    center.removePendingNotificationRequests(withIdentifiers: Self.reminderIDs)
    guard let running else { return }
    for slot in slots.dropLast() {
      guard let next = DayTimeline.next(slots, after: slot), slot.end > Date() else { continue }
      let content = UNMutableNotificationContent()
      content.title = "Time for \(next.stop.name)?"
      content.body = "The plan moves on from \(slot.stop.name). Tap to advance."
      content.categoryIdentifier = Self.notificationCategory
      content.threadIdentifier = "trip-day"
      // The stop id finds the stop again after a skip renumbers the day.
      content.userInfo = ["tripId": running.tripId, "dayId": running.dayId, "index": next.index, "stopId": next.stop.id]
      let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(slot.end.timeIntervalSinceNow, 1), repeats: false)
      try? await center.add(UNNotificationRequest(identifier: "trip-day-\(slot.index)", content: content, trigger: trigger))
    }
  }
}

// MARK: - Reload after a trip write
extension TripDayActivityController {
  /// What a trip write does to the running day.
  nonisolated enum ReloadStep: Equatable, Sendable {
    /// A write to another trip.
    case ignore
    /// The day is gone from the trip, or every stop on it was skipped.
    case end(reportsWalk: Bool)
    case unchanged
    case apply(slots: [TimelineSlot], manualIndex: Int?)
  }

  /// An edit, a fix, a skip or an Undo wrote the trip: the running day is
  /// rebuilt from it (skipped stops left out), on the same current stop.
  func reload(trip: Loci_Trip_TripDraft) async {
    guard let running else { return }
    let step = Self.reloadStep(tripId: running.tripId, dayId: running.dayId, slots: running.slots, manualIndex: manualIndex, trip: trip)
    switch step {
    case .ignore, .unchanged:
      return
    case .end(let reportsWalk):
      await end(reportsWalk: reportsWalk)
    case let .apply(slots, manual):
      manualIndex = manual
      self.running?.slots = slots
      let dayId = running.dayId
      // Another write, an end or a new start may land during each await: this one stops there.
      await fences.arm(places: Self.fenceable(slots), from: slots.first?.coordinate)
      guard Self.isSameRun(self.running, dayId: dayId, slots: slots) else { return }
      await scheduleReminders(slots)
      guard Self.isSameRun(self.running, dayId: dayId, slots: slots) else { return }
      await refresh()
    }
  }

  nonisolated static func reloadStep(
    tripId: String, dayId: String, slots old: [TimelineSlot], manualIndex: Int?, trip: Loci_Trip_TripDraft, calendar: Calendar = .current
  ) -> ReloadStep {
    guard trip.id == tripId else { return .ignore }
    guard let day = trip.days.first(where: { $0.id == dayId }) else { return .end(reportsWalk: false) }
    let new = activeSlots(trip: trip, day: day, calendar: calendar)
    if new.isEmpty { return .end(reportsWalk: true) }
    if new == old { return .unchanged }
    return .apply(slots: new, manualIndex: remapManualIndex(manualIndex, from: old, to: new))
  }

  /// The day's slots without its SKIPPED stops, from the trip's day start.
  nonisolated static func activeSlots(trip: Loci_Trip_TripDraft, day: Loci_Trip_TripDay, calendar: Calendar = .current) -> [TimelineSlot] {
    let dayStart = trip.constraints.hasDayStartMinute ? Int(trip.constraints.dayStartMinute) : nil
    return DayTimeline.activeSlots(day: day, legs: trip.legs, dayStartMinute: dayStart, calendar: calendar)
  }

  /// The manual override on the rebuilt day: the same stop, else the first one
  /// starting at or after it, else past the end (the day is over).
  nonisolated static func remapManualIndex(_ manual: Int?, from old: [TimelineSlot], to new: [TimelineSlot]) -> Int? {
    guard let manual else { return nil }
    // Next tapped past the last stop leaves no old slot to look up.
    guard let was = old.first(where: { $0.index == manual }) else { return new.count }
    if let same = new.first(where: { $0.stop.id == was.stop.id }) { return same.index }
    return new.first { $0.start >= was.start }?.index ?? new.count
  }

  /// The slot a reminder names: its stop's index now, nil once that stop is
  /// gone. A reminder from an older build carries no stop id: its index, never
  /// past the last slot a skip left.
  nonisolated static func reminderSlot(index: Int, stopID: String?, in slots: [TimelineSlot]) -> Int? {
    guard let stopID else { return slots.isEmpty ? nil : min(index, slots.count - 1) }
    return slots.first { $0.stop.id == stopID }?.index
  }

  /// What a relaunch does with the running record, from the trips at hand.
  nonisolated enum AdoptStep: Equatable, Sendable {
    /// The trip is not at hand (an empty or offline list): keep the record.
    case wait
    /// The day is gone from the trip, or every stop on it was skipped.
    case end(reportsWalk: Bool)
    case adopt(slots: [TimelineSlot], cityName: String)
  }

  /// The newest copy of the trip decides: the cached list can be older than the single trip.
  nonisolated static func adoptStep(record: RunningRecord, trips: [Loci_Trip_TripDraft], calendar: Calendar = .current) -> AdoptStep {
    let copies = trips.filter { $0.id == record.tripId }
    guard let trip = copies.max(by: { $0.version < $1.version }) else { return .wait }
    guard let day = trip.days.first(where: { $0.id == record.dayId }) else { return .end(reportsWalk: false) }
    let slots = activeSlots(trip: trip, day: day, calendar: calendar)
    if slots.isEmpty { return .end(reportsWalk: true) }
    return .adopt(slots: slots, cityName: day.cityName.isEmpty ? trip.cityName : day.cityName)
  }

  /// Whether the day a reload started on is still the one running, unchanged.
  static func isSameRun(_ running: Running?, dayId: String, slots: [TimelineSlot]) -> Bool {
    running?.dayId == dayId && running?.slots == slots
  }

  /// The stops reached to report as a walked day, or nil for none.
  nonisolated static func walkedStops(_ last: TripDayAttributes.ContentState?, reportsWalk: Bool) -> Int? {
    guard reportsWalk, let last, last.stopsDone > 0 else { return nil }
    return last.stopsDone
  }
}
