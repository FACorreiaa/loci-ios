import Connect
import CoreLocation
import Foundation
import LociConnectProto
import Testing
import UserNotifications

@testable import loci

private func fix(_ lat: Double, _ lon: Double, accuracy: Double = 5, at time: Date = Date()) -> CLLocation {
  CLLocation(
    coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lon),
    altitude: 0,
    horizontalAccuracy: accuracy,
    verticalAccuracy: 5,
    timestamp: time
  )
}

private func defaults() -> UserDefaults {
  UserDefaults(suiteName: "live-walk-\(UUID().uuidString)") ?? .standard
}

/// Metres north of a point, near enough at these distances.
private func north(of point: CLLocationCoordinate2D, _ meters: Double) -> CLLocationCoordinate2D {
  CLLocationCoordinate2D(latitude: point.latitude + meters / 111_320, longitude: point.longitude)
}

// MARK: - Arrival

struct ArrivalRuleTests {
  private let pin = CLLocationCoordinate2D(latitude: 41.4036, longitude: 2.1744)

  private func location(_ c: CLLocationCoordinate2D, accuracy: Double = 5) -> CLLocation {
    fix(c.latitude, c.longitude, accuracy: accuracy)
  }

  @Test func twoCloseFixesInARowAreAnArrivalAndOneIsNot() {
    var rule = ArrivalRule()
    let near = location(north(of: pin, 30))
    do {
      let arrived = rule.ingest(near, pin: pin, routeEnd: nil, isDoubtful: false)
      #expect(!arrived)
    }
    do {
      let arrived = rule.ingest(near, pin: pin, routeEnd: nil, isDoubtful: false)
      #expect(arrived)
    }
  }

  @Test func aFixFurtherOutStartsTheCountAgain() {
    var rule = ArrivalRule()
    _ = rule.ingest(location(north(of: pin, 30)), pin: pin, routeEnd: nil, isDoubtful: false)
    _ = rule.ingest(location(north(of: pin, 60)), pin: pin, routeEnd: nil, isDoubtful: false)
    do {
      let arrived = rule.ingest(location(north(of: pin, 30)), pin: pin, routeEnd: nil, isDoubtful: false)
      #expect(!arrived)
    }
  }

  /// A vague fix says nothing: it neither counts nor breaks the run.
  @Test func aVagueFixIsPassedOver() {
    var rule = ArrivalRule()
    let near = location(north(of: pin, 10))
    _ = rule.ingest(near, pin: pin, routeEnd: nil, isDoubtful: false)
    do {
      let arrived = rule.ingest(location(north(of: pin, 10), accuracy: 80), pin: pin, routeEnd: nil, isDoubtful: false)
      #expect(!arrived)
    }
    #expect(rule.streak == 1)
    do {
      let arrived = rule.ingest(near, pin: pin, routeEnd: nil, isDoubtful: false)
      #expect(arrived)
    }
    #expect(!ArrivalRule.isAccurate(location(pin, accuracy: -1)))
  }

  /// A big site's pin sits far inside it; the walking route ends at the way in.
  @Test func theEndOfTheRouteCountsAsWellAsThePin() {
    let entrance = north(of: pin, 120)
    let atEntrance = location(north(of: entrance, 20))
    #expect(ArrivalRule.isClose(atEntrance.coordinate, pin: pin, routeEnd: entrance, isDoubtful: false))
    #expect(!ArrivalRule.isClose(atEntrance.coordinate, pin: pin, routeEnd: nil, isDoubtful: false))
    #expect(!ArrivalRule.isClose(location(north(of: entrance, 30)).coordinate, pin: pin, routeEnd: entrance, isDoubtful: false))
  }

  /// A position nobody could check is held to its pin alone, and closer.
  @Test func aDoubtfulStopIsHeldToItsPin() {
    let entrance = north(of: pin, 120)
    #expect(!ArrivalRule.isClose(entrance, pin: pin, routeEnd: entrance, isDoubtful: true))
    #expect(!ArrivalRule.isClose(north(of: pin, 35), pin: pin, routeEnd: nil, isDoubtful: true))
    #expect(ArrivalRule.isClose(north(of: pin, 20), pin: pin, routeEnd: nil, isDoubtful: true))
    #expect(ArrivalRule.isClose(north(of: pin, 35), pin: pin, routeEnd: nil, isDoubtful: false))
  }
}

// MARK: - A walk on a trip day

private func walkStop(_ name: String, _ lat: Double, _ lon: Double) -> WalkStop {
  var poi = Loci_Poi_POIDetailedInfo()
  poi.id = name
  poi.name = name
  poi.latitude = lat
  poi.longitude = lon
  return WalkStop(id: name, name: name, poi: poi, coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lon))
}

/// Porto, three stops ~200 m apart going north.
private let day = WalkDay(
  id: "trip:t:d",
  title: "Day 1",
  stops: [walkStop("A", 41.1480, -8.6100), walkStop("B", 41.1498, -8.6100), walkStop("C", 41.1516, -8.6100)],
  withoutLocation: 0
)
private let start = CLLocationCoordinate2D(latitude: 41.1460, longitude: -8.6100)

/// The trip's ticks, as the day screen would keep them.
@MainActor private final class Trip {
  var statuses: [String: LiveStopStatus] = ["A": .open, "B": .open, "C": .open]
  var marks: [String] = []
  /// Runs while the next tick is on its way to the server.
  var onItsWay: (() async -> Void)?
  /// The server refuses the next tick: the stop goes back to what it was.
  var refusesNext = false

  func ticks(doubtful: Set<String> = []) -> WalkTicks {
    WalkTicks(
      tripID: "t",
      dayID: "d",
      accountID: "u1",
      status: { self.statuses[$0] },
      mark: { id, status in
        let was = self.statuses[id]
        self.marks.append("\(id)=\(status.rawValue)")
        self.statuses[id] = status
        let hook = self.onItsWay
        self.onItsWay = nil
        await hook?()
        if self.refusesNext { self.statuses[id] = was }
        self.refusesNext = false
      },
      doubtful: doubtful
    )
  }
}

@MainActor struct TripWalkTests {
  let sessions = WalkSessionStore(defaults: defaults())

  private func walk() -> StopWalk {
    let navigator = WalkNavigator(directions: { from, to in
      WalkNavigator.Leg(coordinates: [from, to], meters: WalkingRoute.distance(from, to), expectedTravelTime: 120)
    })
    return StopWalk(navigator: navigator, live: false, sessions: sessions)
  }

  /// Two accurate fixes at the stop.
  private func arrive(_ walk: StopWalk, at i: Int) async {
    let c = day.stops[i].coordinate
    await walk.ingest(fix(c.latitude, c.longitude))
    await walk.ingest(fix(c.latitude, c.longitude))
  }

  @Test func startsAtTheFirstStopStillOpen() async {
    let trip = Trip()
    trip.statuses["A"] = .done
    let walk = walk()
    await walk.start(day, from: start, ticks: trip.ticks())
    #expect(walk.phase == .walking)
    #expect(walk.index == 1)
    #expect(walk.visited == [0])
  }

  @Test func aDayAlreadyTickedOffIsDoneAtOnce() async {
    let trip = Trip()
    trip.statuses = ["A": .done, "B": .skipped, "C": .done]
    let walk = walk()
    await walk.start(day, from: start, ticks: trip.ticks())
    #expect(walk.phase == .done)
    #expect(sessions.stored() == nil)
  }

  @Test func arrivingOffersAndTicksNothing() async {
    let trip = Trip()
    let walk = walk()
    await walk.start(day, from: start, ticks: trip.ticks())
    let a = day.stops[0].coordinate
    await walk.ingest(fix(a.latitude, a.longitude))
    #expect(walk.phase == .walking)  // one fix is not enough
    await walk.ingest(fix(a.latitude, a.longitude))
    #expect(walk.phase == .arrived)
    #expect(walk.offer == "A")
    #expect(walk.isOffered(0))
    #expect(trip.marks.isEmpty)
    #expect(walk.visited.isEmpty)
    #expect(walk.navigator.destination?.name == "B")  // the next one, previewed
  }

  @Test func doneTicksTheStopAndTheWalkMovesOn() async {
    let trip = Trip()
    let walk = walk()
    await walk.start(day, from: start, ticks: trip.ticks())
    await arrive(walk, at: 0)
    await walk.answer(done: true)
    #expect(trip.marks == ["A=done"])
    #expect(walk.offer == nil)
    #expect(walk.visited == [0])
    #expect(walk.phase == .arrived)
    #expect(walk.upcoming == 1)
  }

  /// Not yet leaves the stop open on the trip, and this walk does not come back for it.
  @Test func notYetLeavesTheStopOpenAndIsNotOfferedAgain() async {
    let trip = Trip()
    let walk = walk()
    await walk.start(day, from: start, ticks: trip.ticks())
    await arrive(walk, at: 0)
    await walk.answer(done: false)
    #expect(trip.marks.isEmpty)
    #expect(trip.statuses["A"] == .open)
    await walk.walkToNext()
    await arrive(walk, at: 1)
    await walk.answer(done: true)
    await walk.walkToNext()
    await arrive(walk, at: 2)
    await walk.answer(done: true)
    #expect(walk.phase == .done)
    #expect(trip.marks == ["B=done", "C=done"])
  }

  /// Walking on without answering is a "not yet".
  @Test func walkingOnWithoutAnAnswerIsANotYet() async {
    let trip = Trip()
    let walk = walk()
    await walk.start(day, from: start, ticks: trip.ticks())
    await arrive(walk, at: 0)
    await walk.walkToNext()
    #expect(walk.offer == nil)
    #expect(walk.index == 1)
    #expect(trip.marks.isEmpty)
  }

  /// The day's last stop waits for its answer before the day is over.
  @Test func theLastStopWaitsForItsAnswer() async {
    let trip = Trip()
    trip.statuses = ["A": .done, "B": .done, "C": .open]
    let walk = walk()
    await walk.start(day, from: start, ticks: trip.ticks())
    await arrive(walk, at: 2)
    #expect(walk.phase == .arrived)
    #expect(walk.offer == "C")
    await walk.answer(done: true)
    #expect(walk.phase == .done)
    #expect(sessions.stored() == nil)
  }

  @Test func skipTicksTheNextStopSkipped() async {
    let trip = Trip()
    let walk = walk()
    await walk.start(day, from: start, ticks: trip.ticks())
    await arrive(walk, at: 0)
    await walk.answer(done: true)
    await walk.skip()
    #expect(trip.marks == ["A=done", "B=skipped"])
    #expect(walk.upcoming == 2)
    // Walking to it after all opens it again.
    await walk.jump(to: 1)
    #expect(trip.marks.last == "B=open")
    #expect(walk.index == 1)
  }

  /// Overview, the web or a notification ticked a stop meanwhile.
  @Test func aTickMadeElsewhereShowsInTheWalk() async {
    let trip = Trip()
    let walk = walk()
    await walk.start(day, from: start, ticks: trip.ticks())
    trip.statuses["B"] = .done
    await arrive(walk, at: 0)
    #expect(walk.upcoming == 2)
  }

  /// A stop removed from the trip meanwhile is not walked to.
  @Test func aStopTheTripNoLongerHasIsPassedOver() async {
    let trip = Trip()
    let walk = walk()
    await walk.start(day, from: start, ticks: trip.ticks())
    trip.statuses["B"] = nil
    await arrive(walk, at: 0)
    #expect(walk.upcoming == 2)
  }

  /// Back on a walk from a day screen opened anew: its ticks are the ones read.
  @Test func aRunningWalkTakesTheTicksOfTheScreenShowingIt() async {
    let first = Trip()
    let walk = walk()
    await walk.start(day, from: start, ticks: first.ticks())
    let second = Trip()
    second.statuses["B"] = .done
    walk.adopt(second.ticks())
    #expect(walk.visited == [1])
  }

  @Test func doneFromTheNotificationAnswersTheOffer() async {
    let trip = Trip()
    let walk = walk()
    await walk.start(day, from: start, ticks: trip.ticks())
    await arrive(walk, at: 0)
    #expect(await !walk.markDone(stopID: "A", tripID: "other"))
    #expect(await walk.markDone(stopID: "A", tripID: "t"))
    #expect(trip.marks == ["A=done"])
    #expect(walk.offer == nil)
    #expect(walk.upcoming == 1)
  }

  @Test func theWalkIsWrittenDownWhileItRuns() async {
    let trip = Trip()
    let walk = walk()
    let now = Date()
    await walk.start(day, from: start, ticks: trip.ticks(), now: now)
    #expect(sessions.stored() == WalkSession(accountID: "u1", tripID: "t", dayID: "d", startedAt: now, touchedAt: now))
    let later = now.addingTimeInterval(90)
    await walk.ingest(fix(41.1470, -8.6100, at: later))
    #expect(sessions.stored()?.touchedAt == later)
    await walk.end()
    #expect(sessions.stored() == nil)
  }

  /// Near me's plain arrival is untouched; a search's walk still counts its own stops.
  @Test func aWalkWithoutTicksStillMarksOnArrival() async {
    let walk = walk()
    await walk.start(day, from: start)
    let a = day.stops[0].coordinate
    await walk.ingest(fix(a.latitude, a.longitude))
    #expect(walk.phase == .arrived)
    #expect(walk.visited == [0])
    #expect(walk.offer == nil)
    #expect(walk.navigator.arrival == nil)
    #expect(sessions.stored() == nil)
  }
}

// MARK: - Nothing left to walk to

extension TripWalkTests {
  /// A fix a little way off, so it says nothing about any stop.
  private var elsewhere: CLLocation { fix(41.1470, -8.6100) }

  /// "You're at C. Done?", with every other stop done.
  private func atTheLastStop(_ trip: Trip, _ walk: StopWalk) async {
    trip.statuses = ["A": .done, "B": .done, "C": .open]
    await walk.start(day, from: start, ticks: trip.ticks())
    await arrive(walk, at: 2)
  }

  /// Seen on another device while the walk is paused at an answered stop.
  @Test func theLastStopSeenElsewhereEndsTheWalkOnTheNextFix() async {
    let trip = Trip()
    let walk = walk()
    trip.statuses["C"] = .done
    await walk.start(day, from: start, ticks: trip.ticks())
    await arrive(walk, at: 0)
    await walk.answer(done: true)
    #expect(walk.upcoming == 1)
    trip.statuses["B"] = .done
    #expect(walk.phase == .arrived)
    await walk.ingest(elsewhere)
    #expect(walk.phase == .done)
    #expect(sessions.stored() == nil)
    // Asked again, and again: nothing more happens.
    await walk.followTicks()
    await walk.followTicks()
    #expect(walk.phase == .done)
    #expect(trip.marks == ["A=done"])
  }

  /// The walk screen asks as well, for a phone that stands still and gets no fix.
  @Test func askedByTheScreenTheWalkEndsWithoutAFix() async {
    let trip = Trip()
    let walk = walk()
    trip.statuses["C"] = .done
    await walk.start(day, from: start, ticks: trip.ticks())
    await arrive(walk, at: 0)
    await walk.followTicks()
    #expect(walk.isOffered(0), "a question still open holds the walk")
    await walk.answer(done: true)
    await walk.followTicks()
    #expect(walk.phase == .arrived)
    #expect(walk.upcoming == 1)
    trip.statuses["B"] = .done
    await walk.followTicks()
    #expect(walk.phase == .done)
  }

  @Test func aLastDoneOnItsWayDoesNotEndTheWalkUntilItIsTaken() async {
    let trip = Trip()
    let walk = walk()
    await atTheLastStop(trip, walk)
    var phases: [StopWalk.Phase] = []
    trip.onItsWay = {
      await walk.ingest(elsewhere)
      await walk.followTicks()
      phases.append(walk.phase)
    }
    await walk.answer(done: true)
    #expect(phases == [.arrived])
    #expect(walk.phase == .done)
  }

  /// Refused, the stop is open again: the walk still runs, and asks again.
  @Test func aLastDoneTheServerRefusesKeepsTheWalkRunning() async {
    let trip = Trip()
    let walk = walk()
    await atTheLastStop(trip, walk)
    trip.onItsWay = { await walk.ingest(elsewhere) }
    trip.refusesNext = true
    await walk.answer(done: true)
    #expect(trip.statuses["C"] == .open)
    #expect(walk.phase == .arrived)
    #expect(walk.isOffered(2))
    #expect(sessions.stored() != nil)
    await walk.ingest(elsewhere)
    #expect(walk.phase == .arrived)

    await walk.answer(done: true)
    #expect(trip.marks == ["C=done", "C=done"])
    #expect(walk.phase == .done)
  }

  /// The walk's stops all on its own day, but for those named, which are on another.
  private func draft(moved: Set<String> = []) -> Loci_Trip_TripDraft {
    var trip = LiveDayFixtures.trip([
      LiveDayFixtures.day("d", ["A", "B", "C"].filter { !moved.contains($0) }.map { LiveDayFixtures.stop($0) }),
      LiveDayFixtures.day("d2", moved.sorted().map { LiveDayFixtures.stop($0) }, number: 2),
    ])
    trip.id = "t"
    return trip
  }

  /// Refused with the stop still on the walk's day, read from the trip: asked again.
  @Test func aLastDoneRefusedForAStopStillOnItsDayIsAskedAgain() async {
    let trip = Trip()
    let walk = walk()
    trip.statuses = ["A": .done, "B": .done, "C": .open]
    var ticks = trip.ticks()
    let shown = draft()
    ticks.trip = { shown }
    await walk.start(day, from: start, ticks: ticks)
    await arrive(walk, at: 2)
    trip.refusesNext = true
    await walk.answer(done: true)
    #expect(walk.phase == .arrived)
    #expect(walk.isOffered(2))
  }

  /// Moved on the Day tab, which hands the walk no trip: the day screen drops the tick and the
  /// stop stays open, so asking again would never end. The visit is filed, as it always was.
  @Test func doneOnALastStopMovedToAnotherDayEndsTheWalk() async throws {
    let rig = LeftoverRig(LeftoverRig.iberia(lisbon: [.done, .open]))
    var visits: [String] = []
    rig.stopWalk.reportVisit = { visit, _ in visits.append(visit.poiName) }
    try await rig.startDayWalk()
    try await rig.arrive(at: "b")
    #expect(rig.stopWalk.offer == "b")
    rig.store.moveStop("b", toDayID: "d2")
    #expect(TripProgress.dayID(ofStop: "b", in: rig.store.trip) == "d2")

    await rig.stopWalk.answer(done: true)

    #expect(rig.stopWalk.offer == nil)
    #expect(rig.stopWalk.phase == .done)
    #expect(rig.store.status(ofStop: "b") == .open)
    #expect(visits.count == 1)
  }

  @Test func aLastSkipTheServerRefusesKeepsTheWalkRunning() async {
    let trip = Trip()
    let walk = walk()
    trip.statuses["C"] = .done
    await walk.start(day, from: start, ticks: trip.ticks())
    await arrive(walk, at: 0)
    await walk.answer(done: true)
    trip.onItsWay = { await walk.ingest(elsewhere) }
    trip.refusesNext = true
    await walk.skip()
    #expect(walk.phase == .arrived)
    #expect(walk.upcoming == 1)
    #expect(sessions.stored() != nil)
  }

  /// Done on the Lock Screen for the stop that is next, refused.
  @Test func aLastDoneFromTheLockScreenRefusedKeepsTheWalkRunning() async {
    let trip = Trip()
    let walk = walk()
    trip.statuses["C"] = .done
    await walk.start(day, from: start, ticks: trip.ticks())
    await arrive(walk, at: 0)
    await walk.answer(done: true)
    trip.onItsWay = { await walk.ingest(elsewhere) }
    trip.refusesNext = true
    #expect(await walk.markDone(stopID: "B", tripID: "t"))
    #expect(walk.phase == .arrived)
    #expect(walk.upcoming == 1)
  }

  @Test func aWalkWithoutTicksIsLeftAlone() async {
    let walk = walk()
    await walk.start(day, from: start)
    await walk.followTicks()
    #expect(walk.phase == .walking)
    #expect(walk.index == 0)
    let a = day.stops[0].coordinate
    await walk.ingest(fix(a.latitude, a.longitude))
    await walk.ingest(elsewhere)
    await walk.followTicks()
    #expect(walk.phase == .arrived)
    #expect(walk.upcoming == 1)
  }

  /// A day walk still heads for a stop its day lost: only a leftovers walk moves on by itself.
  @Test func aDayWalkHeadingForALostStopIsUnchanged() async {
    let trip = Trip()
    let walk = walk()
    await walk.start(day, from: start, ticks: trip.ticks())
    trip.statuses["A"] = nil
    await walk.ingest(elsewhere)
    #expect(walk.phase == .walking)
    #expect(walk.index == 0)
  }
}

// MARK: - Coming back after a kill

struct WalkSessionStoreTests {
  private let session = WalkSession(accountID: "u1", tripID: "t", dayID: "d", startedAt: Date(), touchedAt: Date())

  @Test func aWalkCutOffLatelyComesBackForItsAccount() {
    let store = WalkSessionStore(defaults: defaults())
    store.save(session)
    #expect(store.fresh(accountID: "u1", now: session.touchedAt.addingTimeInterval(600)) == session)
  }

  @Test func anotherAccountsWalkIsDropped() {
    let store = WalkSessionStore(defaults: defaults())
    store.save(session)
    #expect(store.fresh(accountID: "u2") == nil)
    #expect(store.stored() == nil)
    store.save(session)
    // No account yet (a locked phone, a launch still loading): nothing is decided.
    #expect(store.fresh(accountID: "") == nil)
    #expect(store.stored() == session)
  }

  @Test func anOldWalkIsOver() {
    let store = WalkSessionStore(defaults: defaults())
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Europe/Madrid") ?? .current
    let morning = calendar.date(from: DateComponents(year: 2026, month: 12, day: 10, hour: 9)) ?? Date()
    var old = session
    old.touchedAt = morning
    store.save(old)
    #expect(store.fresh(accountID: "u1", now: morning.addingTimeInterval(4 * 3600), calendar: calendar) == nil)
    // Nor one from late yesterday, however recent.
    old.touchedAt = morning.addingTimeInterval(-10 * 3600)
    store.save(old)
    #expect(store.fresh(accountID: "u1", now: morning.addingTimeInterval(-8 * 3600 + 7200), calendar: calendar) == nil)
  }

  /// The trip opens on the walk's day, whose Day tab starts the walk again. What is left spans days.
  @Test func theWalkBroughtBackOpensOnItsDay() {
    #expect(WalkResume.route(for: session) == .tripDay(id: "t", dayID: "d"))
    var left = session
    left.dayID = "left:porto"
    #expect(WalkResume.route(for: left) == .trip(id: "t"))
    left.dayID = "left:"
    #expect(WalkResume.route(for: left) == .trip(id: "t"))
  }

  @Test func touchingWritesAtMostOnceAMinute() {
    let store = WalkSessionStore(defaults: defaults())
    store.save(session)
    store.touch(now: session.touchedAt.addingTimeInterval(30))
    #expect(store.stored()?.touchedAt == session.touchedAt)
    store.touch(now: session.touchedAt.addingTimeInterval(61))
    #expect(store.stored()?.touchedAt == session.touchedAt.addingTimeInterval(61))
  }
}

// MARK: - Done from the Lock Screen

@MainActor struct WalkStopPromptTests {
  private func ticks() -> WalkTicks {
    WalkTicks(tripID: "t", dayID: "d", accountID: "u1", status: { _ in .open }, mark: { _, _ in })
  }

  @Test func theNotificationCarriesTheWholeTick() throws {
    let observed = Date(timeIntervalSince1970: 1_800_000_000)
    let arrival = try #require(StopMark.Fix(fix(41.1480, -8.6100, accuracy: 8, at: observed)))
    let info = WalkStopPrompt.userInfo(ticks: ticks(), stopID: "A", fix: arrival)
    let now = Date()
    let mark = try #require(WalkStopPrompt.mark(from: info, now: now))
    #expect(mark == StopMark(accountID: "u1", tripID: "t", dayID: "d", stopID: "A", status: .done, markedAt: now, fix: arrival, visit: nil))
    #expect(WalkStopPrompt.mark(from: [WalkStopPrompt.Key.tripID: "t"]) == nil)
    #expect(WalkStopPrompt.mark(from: WalkStopPrompt.userInfo(ticks: ticks(), stopID: "", fix: nil)) == nil)
  }

  @Test func theCategoryHasADoneButtonAndIsRegistered() {
    #expect(WalkStopPrompt.category.actions.map(\.identifier) == [WalkStopPrompt.done])
    #expect(NotificationCategory.all.contains { $0.identifier == NotificationCategory.lociWalkStop })
  }

  /// The app was killed since it asked: the tick is sent from here.
  @Test func doneWithNoWalkRunningSendsTheTick() async {
    let marks = FakeMarks()
    let outbox = StopMarkOutbox(defaults: defaults())
    let info = WalkStopPrompt.userInfo(ticks: ticks(), stopID: "A", fix: nil)
    await WalkStopPrompt.handle(
      actionIdentifier: WalkStopPrompt.done,
      userInfo: info,
      walk: StopWalk(live: false, sessions: WalkSessionStore(defaults: defaults())),
      currentAccount: "u1",
      outbox: outbox,
      client: marks.client
    )
    #expect(await marks.sent.map(\.stopID) == ["A"])
    #expect(outbox.all().isEmpty)
  }

  /// Kept for its own account, which may simply not be readable yet; never sent for another.
  @Test func doneSendsNothingForAnotherAccount() async {
    let marks = FakeMarks()
    let outbox = StopMarkOutbox(defaults: defaults())
    await WalkStopPrompt.handle(
      actionIdentifier: WalkStopPrompt.done,
      userInfo: WalkStopPrompt.userInfo(ticks: ticks(), stopID: "A", fix: nil),
      walk: StopWalk(live: false, sessions: WalkSessionStore(defaults: defaults())),
      currentAccount: "u2",
      outbox: outbox,
      client: marks.client
    )
    #expect(await marks.sent.isEmpty)
    #expect(outbox.marks(accountID: "u2", tripID: "t").isEmpty)
    #expect(outbox.marks(accountID: "u1", tripID: "t").map(\.stopID) == ["A"])
  }

  /// Offline: kept, and the day screen sends it when it next opens.
  @Test func doneOfflineIsKept() async {
    let marks = FakeMarks()
    await marks.failAlways(TripRPCError(code: .unavailable, message: ""))
    let outbox = StopMarkOutbox(defaults: defaults())
    await WalkStopPrompt.handle(
      actionIdentifier: WalkStopPrompt.done,
      userInfo: WalkStopPrompt.userInfo(ticks: ticks(), stopID: "A", fix: nil),
      walk: StopWalk(live: false, sessions: WalkSessionStore(defaults: defaults())),
      currentAccount: "u1",
      outbox: outbox,
      client: marks.client
    )
    #expect(outbox.all().map(\.stopID) == ["A"])
  }
}

/// Already standing at the next stop when the leg starts: iOS sends no new fix.
@MainActor struct StandingStillTests {
  @Test func aWalkerAlreadyAtTheStopIsOfferedIt() async {
    let navigator = WalkNavigator(directions: { from, to in
      WalkNavigator.Leg(coordinates: [from, to], meters: WalkingRoute.distance(from, to), expectedTravelTime: 120)
    })
    let walk = StopWalk(navigator: navigator, live: false, sessions: WalkSessionStore(defaults: defaults()))
    let trip = Trip()
    trip.statuses["A"] = .done
    let b = day.stops[1].coordinate
    await walk.ingest(fix(b.latitude, b.longitude))
    await walk.start(day, from: b, ticks: trip.ticks())
    #expect(walk.offer == "B")
    #expect(trip.marks.isEmpty)
  }

  /// A fix kept from a walk long ended is not where this one starts.
  @Test func aFixFromAnEarlierWalkDoesNotCount() async {
    let navigator = WalkNavigator(directions: { from, to in
      WalkNavigator.Leg(coordinates: [from, to], meters: WalkingRoute.distance(from, to), expectedTravelTime: 120)
    })
    let walk = StopWalk(navigator: navigator, live: false, sessions: WalkSessionStore(defaults: defaults()))
    let trip = Trip()
    trip.statuses["A"] = .done
    let b = day.stops[1].coordinate
    await walk.ingest(fix(b.latitude, b.longitude, at: Date().addingTimeInterval(-600)))
    await walk.start(day, from: start, ticks: trip.ticks())
    #expect(walk.offer == nil)
    #expect(walk.phase == .walking)
  }
}
