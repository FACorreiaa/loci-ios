@preconcurrency import ActivityKit
import CoreLocation
import Foundation
import LociConnectProto
import Observation
import UIKit
import UserNotifications

/// Walking a day stop by stop: directions to one stop at a time, a pause at
/// each ("You're at X"), and the next leg only when the person taps Walk to
/// next. The directions, rerouting and arrival come from `WalkNavigator`,
/// the same as Near me. Trip-day mode is separate and may run alongside.
///
/// A walk on a trip day the traveller owns (`WalkTicks`) keeps no progress of
/// its own: the trip's ticks say which stops are left, the walk starts at the
/// next open one, and reaching a stop only offers "Done?" (`ArrivalRule`).
/// It is written down while it runs (`WalkSessionStore`), so a walk the app
/// lost when it was killed comes back. A walk of an itinerary search, which
/// nothing ticks, counts the stops it reached in memory, as it always has.
@MainActor @Observable final class StopWalk {
  static let shared = StopWalk()

  enum Phase: Equatable { case idle, walking, arrived, done }

  struct Summary: Equatable {
    var visited: Int
    var skipped: Int
    var meters: Double
    var steps: Int
  }

  let navigator: WalkNavigator
  let tracker = WalkTracker()
  private(set) var day: WalkDay?
  /// The stop being walked to, or the one just reached.
  private(set) var index = 0
  private(set) var phase = Phase.idle
  private(set) var location: CLLocation?
  /// The trip's ticks, for a walk on a trip day the traveller owns.
  private(set) var ticks: WalkTicks?
  /// The stop reached and not yet answered for: "You're at X. Done?".
  private(set) var offer: String?
  /// A walk with no ticks: the stops reached and passed over.
  private var reached: Set<Int> = []
  private var passed: Set<Int> = []
  /// A trip walk: stops walked away from without an answer. They stay open
  /// on the trip and are not offered again on this walk.
  private var leftOpen: Set<Int> = []
  /// A stop already done that was picked from the list: it is walked to all the same.
  private var revisited: String?
  /// Each stop's status in the trip the walk was last rebuilt from (`rebuild(from:)`): a walk
  /// with no ticks settles what that trip settled. A trip walk's ticks adopt the trip instead.
  private var rebuilt: [String: LiveStopStatus] = [:]
  /// The version of the trip the walk's stops were last read from; 0 when not known.
  private var tripVersion: Int64 = 0
  private var rule = ArrivalRule()
  /// The fix that reached the stop on offer, for its visit once it is Done.
  private var arrivalFix: CLLocation?
  /// Ticks of this walk on their way to the server, which may still refuse them.
  private var ticksOnTheirWay = 0
  private let sessions: WalkSessionStore

  /// A fix older than this, kept from an earlier walk, is dropped at a start.
  static let staleFix: TimeInterval = 120

  /// Off in tests: no pedometer, location loop, Live Activity or notifications.
  let live: Bool
  /// Files the visit a Done stands for. Does nothing unless `live`; tests listen here.
  @ObservationIgnored var reportVisit: (SpotVisit, CLLocation?) -> Void = { _, _ in }
  /// Where the walk last knew the person was, for routes before the first fix.
  private var origin: CLLocationCoordinate2D?
  private var activity: Activity<NearbyWalkAttributes>?
  private var locationTask: Task<Void, Never>?
  private var lastActivityUpdate = Date.distantPast
  /// Bumped by `end()`: work that awaited across an end or a restart checks it
  /// and stops, instead of acting on the walk that replaced it.
  private var generation = 0

  init(navigator: WalkNavigator = WalkNavigator(), live: Bool = true, sessions: WalkSessionStore = WalkSessionStore()) {
    self.navigator = navigator
    self.live = live
    self.sessions = sessions
    if live {
      reportVisit = { ProgressReporter.arrived($0, location: $1) }
      navigator.onArrive = { [weak self] place, location in
        guard let self else { return }
        // On a trip walk arriving is only an offer: the visit is filed once
        // the traveller says Done (`answer`), never for a "not yet".
        guard ticks == nil else {
          arrivalFix = location
          return
        }
        ProgressReporter.arrived(SpotVisit(place, tripID: day?.tripID), location: location)
      }
    }
  }

  var stops: [WalkStop] { day?.stops ?? [] }

  /// The stops reached: ticked done on a trip walk.
  var visited: Set<Int> { ticks.map { indices(with: .done, in: $0) } ?? reached }
  /// The stops passed over: ticked skipped on a trip walk.
  var skipped: Set<Int> { ticks.map { indices(with: .skipped, in: $0) } ?? passed }

  /// The next stop still to see: after the current one, else the first one
  /// passed over earlier. Visited and skipped stops are never offered again,
  /// nor, on a trip walk, a stop walked away from without an answer.
  var upcoming: Int? { Self.nextIndex(after: index, count: stops.count, settled: settled) }

  private var settled: Set<Int> {
    guard ticks != nil else { return visited.union(skipped).union(settledByTrip) }
    // A stop the trip no longer has is settled too: there is nothing to walk to.
    let gone = Set(stops.indices.filter { isLost(stops[$0].id) })
    return visited.union(skipped).union(leftOpen).union(gone)
  }

  /// The stops the last rebuilt trip had done or skipped.
  private var settledByTrip: Set<Int> {
    Set(stops.indices.filter { rebuilt[stops[$0].id] == .done || rebuilt[stops[$0].id] == .skipped })
  }

  private func indices(with status: LiveStopStatus, in ticks: WalkTicks) -> Set<Int> {
    Set(stops.indices.filter { ticks.status(stops[$0].id) == status })
  }

  /// Whether the stop is the one on offer.
  func isOffered(_ i: Int) -> Bool { stops.indices.contains(i) && offer == stops[i].id }

  var progressText: String { "\(index + 1) of \(stops.count)" }

  var summary: Summary {
    Summary(visited: visited.count, skipped: skipped.count, meters: tracker.distanceMeters, steps: tracker.steps)
  }

  func isWalking(key: String) -> Bool { phase != .idle && day?.id == key }

  func start(_ day: WalkDay, from here: CLLocationCoordinate2D, ticks: WalkTicks? = nil, now: Date = Date()) async {
    await end()
    let current = generation
    guard !day.stops.isEmpty else { return }
    // A fix kept from an earlier walk says nothing about where this one starts.
    if let kept = location, now.timeIntervalSince(kept.timestamp) > Self.staleFix { location = nil }
    self.day = day
    self.ticks = ticks
    tripVersion = day.tripVersion
    origin = here
    navigator.arrival = ticks == nil ? nil : { [weak self] in self?.isAtStop($0) ?? false }
    if let ticks {
      sessions.save(WalkSession(accountID: ticks.accountID, tripID: ticks.tripID, dayID: ticks.dayID, startedAt: now, touchedAt: now))
    }
    // A trip walk starts at the first stop still open: the rest were ticked.
    guard let first = Self.nextIndex(after: -1, count: day.stops.count, settled: settled) else {
      await finish()
      return
    }
    if live { await startLive(title: day.title) }
    guard current == generation else { return }
    await walk(to: first)
  }

  /// A location fix: trims the route, and on arrival pauses at the stop.
  func ingest(_ location: CLLocation) async {
    self.location = location
    origin = location.coordinate
    if ticks != nil { sessions.touch(now: location.timestamp) }
    let current = generation
    let target = index
    await followTicks()
    // Moved on to another stop: that walk has already read this fix.
    guard current == generation, phase == .walking, index == target else { return }
    navigator.ingest(location)
    guard navigator.arrivedAt != nil else { return }
    navigator.dismissArrival()
    if ticks == nil {
      reached.insert(index)
    } else {
      // Only offered: nothing is ticked until the traveller says so.
      offer = stops[index].id
    }
    await notifyArrival()
    guard current == generation else { return }
    await arrived()
    refreshActivity(force: true)
  }

  /// The answer to "You're at X. Done?". Not yet leaves the stop open on the
  /// trip; this walk moves on without it.
  func answer(done: Bool) async {
    guard let offered = offer, let i = stops.firstIndex(where: { $0.id == offered }) else { return }
    offer = nil
    withdrawArrival(offered)
    if done {
      // Nothing to tick on a stop the trip lost, which may also happen while its tick is sent.
      if !isLost(offered) { await tick(offered, .done) }
      if keepsOffer(of: offered) {
        offer = offered
        refreshActivity(force: true)
        return
      }
      // Looked up again: a rebuild during the tick may have moved the stop, or taken it out.
      if !isLost(offered), let stop = stops.first(where: { $0.id == offered }) {
        fileVisit(stop)
      } else {
        arrivalFix = nil
      }
    } else {
      leftOpen.insert(i)
    }
    guard phase != .idle else { return }
    await arrived()
    refreshActivity(force: true)
  }

  /// The visit a Done stands for. After the tick, so that a server which filed
  /// it with the tick (`StopVisitLedger`) is not sent RecordVisit as well; an
  /// older server still is.
  private func fileVisit(_ stop: WalkStop) {
    let fix = arrivalFix ?? location
    arrivalFix = nil
    guard let ticks else { return }
    reportVisit(SpotVisit(stop.poi, tripID: ticks.tripID), fix)
  }

  /// A walk already running on this trip, reached again from its day screen:
  /// it reads the ticks of the screen now showing, not of the one it began on.
  func adopt(_ ticks: WalkTicks?) {
    guard phase != .idle, let ticks, self.ticks?.tripID == ticks.tripID else { return }
    self.ticks = ticks
  }

  /// Done from the arrival notification, when this walk is the one that
  /// raised it. False when it is not: the caller ticks the stop itself.
  func markDone(stopID: String, tripID: String) async -> Bool {
    guard phase != .idle, let ticks, ticks.tripID == tripID, stops.contains(where: { $0.id == stopID }) else { return false }
    if offer == stopID {
      await answer(done: true)
    } else {
      await tick(stopID, .done)
      if phase == .arrived { await arrived() }
    }
    return true
  }

  func walkToNext() async {
    guard phase == .arrived, let next = upcoming else { return }
    // Walking on without an answer is a "not yet".
    if let offered = offer, let i = stops.firstIndex(where: { $0.id == offered }) {
      offer = nil
      withdrawArrival(offered)
      leftOpen.insert(i)
    }
    await walk(to: next)
  }

  /// Leave the next stop out and preview the one after it.
  func skip() async {
    guard phase == .arrived, let next = upcoming else { return }
    if ticks != nil {
      await tick(stops[next].id, .skipped)
    } else {
      passed.insert(next)
    }
    await arrived()
    refreshActivity(force: true)
  }

  func jump(to target: Int) async {
    guard stops.indices.contains(target), phase != .idle, phase != .done else { return }
    if let offered = offer, offered != stops[target].id, let i = stops.firstIndex(where: { $0.id == offered }) {
      offer = nil
      withdrawArrival(offered)
      leftOpen.insert(i)
    }
    leftOpen.remove(target)
    let stopID = stops[target].id
    if let ticks {
      revisited = ticks.status(stopID) == .done ? stopID : nil
      // Walking to a stop is wanting to see it after all.
      if ticks.status(stopID) == .skipped { await tick(stopID, .open) }
    } else {
      passed.remove(target)
    }
    // Found again by id: a rebuild during the tick may have moved the stop, or taken it out.
    guard let chosen = stops.firstIndex(where: { $0.id == stopID }), phase != .idle, phase != .done else { return }
    await walk(to: chosen)
  }

  /// Ends the walk. The last fix is kept: it is where the person is, and the
  /// next walk's first stop may already be under their feet.
  func end() async {
    generation += 1
    if live { await stopLive() }
    navigator.end()
    navigator.arrival = nil
    if let offer { withdrawArrival(offer) }
    if ticks != nil { sessions.clear() }
    day = nil
    ticks = nil
    offer = nil
    index = 0
    phase = .idle
    reached = []
    passed = []
    leftOpen = []
    revisited = nil
    rebuilt = [:]
    arrivalFix = nil
    rule.reset()
    origin = location?.coordinate
  }

  /// The first unsettled stop after `current`, else the first one before it.
  nonisolated static func nextIndex(after current: Int, count: Int, settled: Set<Int>) -> Int? {
    let after = max(current + 1, 0)..<max(count, current + 1)
    let before = 0..<min(max(current, 0), count)
    return Array(after).first { !settled.contains($0) } ?? Array(before).first { !settled.contains($0) }
  }

  // MARK: - Lock Screen, location, notifications

  nonisolated static func contentState(
    phase: Phase,
    stopName: String?,
    progress: String,
    meters: Double?,
    eta: TimeInterval?,
    steps: Int,
    walked: Double
  ) -> NearbyWalkAttributes.ContentState {
    switch phase {
    case .walking:
      return NearbyWalkAttributes.ContentState(
        steps: steps,
        distanceMeters: walked,
        placesNearby: 0,
        destinationName: stopName,
        destinationMeters: meters,
        etaSeconds: eta,
        stopProgress: progress
      )
    case .arrived:
      return NearbyWalkAttributes.ContentState(
        steps: steps,
        distanceMeters: walked,
        placesNearby: 0,
        destinationName: stopName.map { "At \($0)" },
        stopProgress: progress
      )
    case .done, .idle:
      return NearbyWalkAttributes.ContentState(steps: steps, distanceMeters: walked, placesNearby: 0, destinationName: "Day walked")
    }
  }

  private var currentContent: NearbyWalkAttributes.ContentState {
    Self.contentState(
      phase: phase,
      stopName: stops.indices.contains(index) ? stops[index].name : nil,
      progress: progressText,
      meters: navigator.isNavigating ? navigator.remainingMeters : nil,
      eta: navigator.isNavigating ? navigator.eta : nil,
      steps: tracker.steps,
      walked: tracker.distanceMeters
    )
  }

  /// At most one update every few seconds, like the Near me walk.
  func refreshActivity(force: Bool = false) {
    guard let activity, force || Date().timeIntervalSince(lastActivityUpdate) > 5 else { return }
    lastActivityUpdate = Date()
    let state = currentContent
    Task { await activity.update(ActivityContent(state: state, staleDate: nil)) }
  }

  private func startLive(title: String) async {
    await NearbyWalk.shared.stop()
    // Never leave a loop or a Lock Screen card behind from an earlier start.
    await stopLive()
    // Nor one a killed app left on the Lock Screen: a walk brought back
    // starts its own. Near me has just been stopped, so none is running.
    for orphan in Activity<NearbyWalkAttributes>.activities {
      await orphan.end(nil, dismissalPolicy: .immediate)
    }
    tracker.start()
    if ActivityAuthorizationInfo().areActivitiesEnabled {
      let attributes = NearbyWalkAttributes(startedAt: Date(), radiusKm: 0, title: title)
      activity = try? Activity.request(attributes: attributes, content: ActivityContent(state: currentContent, staleDate: nil), pushType: nil)
    }
    // Same loop as NearbyWalk: with the `location` background mode it keeps the
    // walk going, and arrival detected, while the phone is locked.
    locationTask = Task { [weak self] in
      let session = CLServiceSession(authorization: .whenInUse)
      defer { session.invalidate() }
      do {
        for try await update in CLLocationUpdate.liveUpdates() {
          guard let self else { return }
          if let location = update.location { await self.ingest(location) }
          self.refreshActivity()
        }
      } catch {}
    }
  }

  private func stopLive() async {
    locationTask?.cancel()
    locationTask = nil
    tracker.stop()
    if let activity {
      self.activity = nil
      let state = currentContent
      await activity.end(ActivityContent(state: state, staleDate: nil), dismissalPolicy: .immediate)
    }
  }

  /// Arrival with the app in the background: say so on the Lock Screen. On a
  /// trip walk it asks "Done?", with a Done button that ticks the stop without
  /// opening the app. A doubtful stop is only offered on screen: a position
  /// nobody could check is no reason to buzz a pocket.
  private func notifyArrival() async {
    guard live, UIApplication.shared.applicationState != .active, stops.indices.contains(index) else { return }
    let stop = stops[index]
    if let ticks, ticks.doubtful.contains(stop.id) { return }
    let content = UNMutableNotificationContent()
    if let ticks {
      content.title = "You're at \(stop.name). Done?"
      content.body = upcoming.map { "Next: \(stops[$0].name)." } ?? "It's the day's last stop."
      content.categoryIdentifier = NotificationCategory.lociWalkStop
      content.userInfo = WalkStopPrompt.userInfo(ticks: ticks, stopID: stop.id, fix: location.flatMap(StopMark.Fix.init))
    } else {
      content.title = "You're at \(stop.name) (\(progressText))"
      content.body = upcoming.map { "Next: \(stops[$0].name). Open Lugarly to walk on." } ?? "That was the last stop."
    }
    content.sound = .default
    content.threadIdentifier = "walk-day"
    let request = UNNotificationRequest(identifier: Self.notificationID(stop.id), content: content, trigger: nil)
    try? await UNUserNotificationCenter.current().add(request)
  }

  /// One arrival notification per stop.
  nonisolated static func notificationID(_ stopID: String) -> String { "walk-day-\(stopID)" }

  /// Answered in the app: the question on the Lock Screen is gone too.
  private func withdrawArrival(_ stopID: String) {
    guard live else { return }
    UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [Self.notificationID(stopID)])
  }

  // MARK: - Private

  private func walk(to target: Int) async {
    let current = generation
    index = target
    phase = .walking
    rule.reset()
    let stop = stops[target]
    if navigator.destination?.stableID != stop.poi.stableID || navigator.leg == nil, let origin {
      await navigator.preview(to: stop.poi, from: origin)
    }
    guard current == generation else { return }
    navigator.start()
    refreshActivity(force: true)
    // A fix that came in before following began (or none will come, because
    // the person is standing still at the stop) must still count. Standing
    // still, iOS sends no second fix, so on a trip walk that one is held for
    // two: it is where the person already was, not a jump of the GPS.
    if let location {
      if ticks != nil { _ = isAtStop(location) }
      await ingest(location)
    }
  }

  /// At `index`: preview the next stop, or finish the day. A stop still on
  /// offer keeps the walk at it, even when it is the last.
  private func arrived() async {
    guard let next = upcoming else {
      if offer != nil {
        navigator.end()
        phase = .arrived
        return
      }
      await finish()
      return
    }
    phase = .arrived
    if navigator.destination?.stableID != stops[next].poi.stableID || navigator.leg == nil, let origin {
      await navigator.preview(to: stops[next].poi, from: origin)
    }
  }

  /// The day is over: stop GPS and the pedometer now, not when Done is
  /// tapped. The counts stay for the summary.
  private func finish() async {
    navigator.end()
    phase = .done
    if ticks != nil { sessions.clear() }
    if live { await stopLive() }
  }

  /// The arrival rule for a trip walk, given each fix while walking.
  private func isAtStop(_ location: CLLocation) -> Bool {
    guard stops.indices.contains(index) else { return false }
    let stop = stops[index]
    return rule.ingest(
      location,
      pin: stop.coordinate,
      routeEnd: navigator.leg?.coordinates.last,
      isDoubtful: ticks?.doubtful.contains(stop.id) ?? false
    )
  }
}

// MARK: - Ticks made elsewhere

extension StopWalk {
  /// A tick made on another device reaches a walk only through what its ticks answer. Paused at
  /// an answered stop with nothing left to walk to, the walk is over. Asked on every fix, and by
  /// the walk screen when `upcoming` changes; asking again changes nothing.
  ///
  /// A leftovers walk lets go here of a stop taken out on the Day tab, which hands it no trip, and
  /// of one ticked there: it goes on with no screen up, and must come to an end by itself.
  func followTicks() async {
    if day?.leftCityKey != nil {
      let current = stops.indices.contains(index) ? stops[index].id : nil
      if let stopID = phase == .walking ? current : offer, isLost(stopID) || isSeenToElsewhere(stopID) {
        await followLeftovers()
        return
      }
    }
    // A tick the server may still refuse leaves its stop open again, so it is waited for.
    guard ticks != nil, phase == .arrived, offer == nil, upcoming == nil, ticksOnTheirWay == 0 else { return }
    await finish()
  }

  /// The stop walked to was done or skipped, or the one asked about done, by no tick of this walk's
  /// own that the server may still refuse. A stop skipped elsewhere can still be seen: its question stays.
  private func isSeenToElsewhere(_ stopID: String) -> Bool {
    guard ticksOnTheirWay == 0, stopID != revisited, let status = ticks?.status(stopID) else { return false }
    return status == .done || (phase == .walking && status == .skipped)
  }

  /// The trip no longer has the stop. The trip is looked at as well, because the day screen
  /// still answers for a lost stop it once ticked.
  private func isLost(_ stopID: String) -> Bool {
    guard let ticks else { return false }
    if ticks.status(stopID) == nil { return true }
    guard let trip = ticks.trip?() else { return false }
    return TripProgress.dayID(ofStop: stopID, in: trip) == nil
  }

  private func tick(_ stopID: String, _ status: LiveStopStatus) async {
    ticksOnTheirWay += 1
    defer { ticksOnTheirWay -= 1 }
    await ticks?.mark(stopID, status)
  }

  /// The server refused the Done of the last stop left, and the traveller is still there: the
  /// question is asked again, or the walk would end with the stop open. Not for a stop that left
  /// the walk's day: the day screen drops its tick, so every Done would ask again.
  private func keepsOffer(of stopID: String) -> Bool {
    phase == .arrived && stops.indices.contains(index) && stops[index].id == stopID
      && upcoming == nil && ticks?.status(stopID) == .open && !isLost(stopID) && isOnItsDay(stopID)
  }

  /// A day walk's stop is still on the day walked. A leftovers walk spans days.
  private func isOnItsDay(_ stopID: String) -> Bool {
    guard let ticks, ticks.dayOf == nil, let trip = ticks.trip?() else { return true }
    return TripProgress.dayID(ofStop: stopID, in: trip) == ticks.dayID
  }
}

// MARK: - Fix my day

extension StopWalk {
  /// The trip after an AI edit, a fix or an Undo (`TripEditApplier`). A walk running on one of its
  /// days follows it: every stop keeps its state by id, and the stop being walked to stays the
  /// target unless the trip took it out or settled it. A walk on another trip or day is left alone,
  /// and a DONE tick never moves a walk by this path. Arrived, the next stop is previewed again.
  func rebuild(from trip: Loci_Trip_TripDraft) async {
    guard phase == .walking || phase == .arrived, let old = day, old.tripID == trip.id else { return }
    // The same version has the same stops. A tick moves no version, so a copy read before one was
    // taken would open that stop again; a walk with ticks reads every status from them anyway.
    if ticks != nil, tripVersion > 0, trip.version == tripVersion { return }
    tripVersion = trip.version
    // The day screen behind the ticks shows the trip first, so a stop it adds or puts back is
    // not taken for gone, and one it skips is not offered next.
    ticks?.adopt?(trip)
    guard old.leftCityKey == nil else {
      await followLeftovers()
      return
    }
    guard let dayID = old.tripDayID, let tripDay = trip.days.first(where: { $0.id == dayID }) else { return }
    let next = WalkDay.from(trip: trip, day: tripDay)
    // Before the early return: a skip keeps every id, and still settles the stop.
    rebuilt = Dictionary(tripDay.stops.map { ($0.id, LiveStopStatus($0.status)) }) { first, _ in first }
    let currentID = stops.indices.contains(index) ? stops[index].id : nil
    let position = currentID.flatMap { id in next.stops.firstIndex { $0.id == id } }
    let isSkipped = currentID.map { rebuilt[$0] == .skipped || ticks?.status($0) == .skipped } ?? false
    if next.stops.map(\.id) == stops.map(\.id), position != nil, !isSkipped {
      // R16: a skip of the next stop keeps every id, and the preview must still move on.
      if phase == .arrived {
        await arrived()
        refreshActivity(force: true)
      }
      return
    }
    // "Done?" for a stop the trip took out or skipped is no longer a question.
    if let offered = offer, !next.stops.contains(where: { $0.id == offered }) || rebuilt[offered] == .skipped {
      offer = nil
      withdrawArrival(offered)
    }
    leftOpen = Self.remap(leftOpen, from: stops, to: next.stops)
    reached = Self.remap(reached, from: stops, to: next.stops)
    passed = Self.remap(passed, from: stops, to: next.stops)
    day = next
    if let position, phase == .arrived || !settled.contains(position) {
      index = position
      if phase == .arrived {
        await arrived()
      }
      refreshActivity(force: true)
      return
    }
    guard let target = Self.nextIndex(after: -1, count: stops.count, settled: settled) else {
      await finish()
      return
    }
    await walk(to: target)
  }

  /// A leftovers walk keeps the stops and order it opened with, whatever the trip now says: its
  /// ticks tell which are settled or gone. Heading for one of those, it goes on to the next.
  private func followLeftovers() async {
    if phase == .walking {
      guard settled.contains(index) else { return }
      guard let next = Self.nextIndex(after: index, count: stops.count, settled: settled) else {
        await finish()
        return
      }
      await walk(to: next)
      return
    }
    // A Done could not be ticked on a stop the trip lost, nor on one done already. One skipped
    // elsewhere can still be.
    if let offered = offer, isLost(offered) || isSeenToElsewhere(offered) {
      offer = nil
      arrivalFix = nil
      withdrawArrival(offered)
    }
    await arrived()
    refreshActivity(force: true)
  }

  /// Positions in `old` moved to where the same stop sits in `new`; a stop `new` lacks is dropped.
  nonisolated static func remap(_ indices: Set<Int>, from old: [WalkStop], to new: [WalkStop]) -> Set<Int> {
    let position = Dictionary(new.enumerated().map { ($1.id, $0) }) { first, _ in first }
    return Set(indices.compactMap { old.indices.contains($0) ? position[old[$0].id] : nil })
  }
}
