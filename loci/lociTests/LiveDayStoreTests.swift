import Connect
import CoreLocation
import Foundation
import LociConnectProto
import SwiftProtobuf
import Testing

@testable import loci

@MainActor @Suite(.serialized) struct LiveDayStoreTests {
  private typealias Fixtures = LiveDayFixtures
  private typealias Support = LiveDayTestSupport

  /// A store with every dependency a double, and the doubles to script.
  private struct Rig {
    let store: LiveDayStore
    let server: FakeTripServer
    let marks: FakeMarks
    let directions: FakeDirections
    let outbox: StopMarkOutbox
    let preferences: OriginStore
    let cache: RouteLegCache
    let clock: FakeClock
    /// The waits before a retry and a refetch, in the test's hands.
    let pause: ManualDelay
  }

  /// The account signed in on the phone.
  private final class Account {
    var id = "me"
  }

  private func rig(_ trip: Loci_Trip_TripDraft, like other: Rig? = nil, account: Account? = nil) -> Rig {
    let suite = UserDefaults(suiteName: "live-day-store-\(UUID().uuidString)") ?? .standard
    let server = other?.server ?? FakeTripServer(trip)
    let marks = other?.marks ?? FakeMarks()
    let directions = other?.directions ?? FakeDirections()
    let outbox = other?.outbox ?? StopMarkOutbox(defaults: suite)
    let preferences = other?.preferences ?? OriginStore(defaults: suite)
    let clock = other?.clock ?? FakeClock()
    let pause = ManualDelay()
    let account = account ?? Account()
    let cache =
      other?.cache
      ?? RouteLegCache(directions: directions.closure, pacing: .init(limit: 10_000), now: { clock.now() }, sleep: { clock.sleep($0) })
    let store = LiveDayStore(
      trip: trip,
      dayID: "d1",
      client: server.client,
      marks: marks.client,
      cache: cache,
      preferences: preferences,
      outbox: outbox,
      ledger: StopVisitLedger(defaults: suite),
      accountID: { account.id },
      delay: { _ in },
      pause: pause.closure,
      now: { clock.now() }
    )
    return Rig(
      store: store,
      server: server,
      marks: marks,
      directions: directions,
      outbox: outbox,
      preferences: preferences,
      cache: cache,
      clock: clock,
      pause: pause
    )
  }

  /// a, b, c (and more), 1.1 km apart, with a hotel 1.1 km south of a.
  private func trip(_ ids: [String] = ["a", "b", "c"], hotel: Bool = true) -> Loci_Trip_TripDraft {
    var trip = Fixtures.trip(stops: ids)
    if hotel { trip.stays = [Fixtures.stay(city: "Lisbon", north: -1)] }
    return trip
  }

  private func settle(_ store: LiveDayStore) async {
    // A refresh can start another (a save settling), so wait for the last one.
    var seen: Task<Void, Never>?
    while let task = store.routeTask, task != seen {
      await task.value
      seen = task
    }
  }

  private let down = TripRPCError(code: .unavailable, message: "down")

  // MARK: Route

  @Test func fetchesTheSelectedModeThenTheOthersForTheirTotals() async throws {
    let rig = rig(trip())
    rig.store.updateLocation(.denied)
    await settle(rig.store)

    #expect(rig.store.origin?.choice == .hotel)
    #expect(rig.store.plan.map(\.toStopID) == ["a", "b", "c"])
    #expect(rig.store.route.allSatisfy { $0.route?.isEstimate == false && !$0.isDashed })
    #expect(rig.store.totals(for: .walk) == RouteTotals([RouteLeg(coordinates: [], meters: 3000, seconds: 1800)]))
    for mode in TravelMode.allCases {
      #expect(rig.store.totals(for: mode) != nil)
      #expect(await rig.directions.count(mode) == 3)
    }
    // The selected mode's legs were asked for before any other mode's.
    #expect(await rig.directions.calls.prefix(3).allSatisfy { $0.mode == .walk })
  }

  @Test func aReorderFetchesOnlyTheLegsItChanged() async {
    let rig = rig(trip(["a", "b", "c", "d"]))
    rig.store.updateLocation(.denied)
    await settle(rig.store)
    #expect(await rig.directions.count(.walk) == 4)

    // hotel→a→b→d→c: only b→d and d→c are new.
    rig.store.drop(stopID: "d", toIndex: 2)
    #expect(rig.store.stops.map(\.id) == ["a", "b", "d", "c"])
    #expect(rig.store.plan.map(\.toStopID) == ["a", "b", "d", "c"])
    await rig.store.leave()
    await settle(rig.store)
    #expect(await rig.directions.count(.walk) == 6)
    #expect(rig.store.route.allSatisfy { $0.route != nil })
  }

  @Test func aFailedLegIsADashedEstimateAndIsAskedAgain() async throws {
    let rig = rig(trip(["a"]))
    await rig.directions.failAlways(.failed)
    rig.store.updateLocation(.denied)
    await settle(rig.store)

    let leg = try #require(rig.store.route.first)
    #expect(leg.route?.isEstimate == true)
    #expect(leg.isDashed)
    #expect(rig.store.totals(for: .walk)?.isEstimate == true)
    // Transit has no usual speed, so its estimate has no time.
    #expect(rig.store.totals(for: .transit)?.seconds == nil)

    await rig.directions.failAlways(nil)
    await rig.store.refreshRoute()
    #expect(rig.store.route.first?.route?.isEstimate == false)
    #expect(rig.store.totals(for: .walk)?.isEstimate == false)
  }

  @Test func aLegToADoubtfulStopIsDashedAndLabelled() async {
    var trip = trip(["a", "b"])
    trip.days[0].stops[0].check.status = .checked
    trip.days[0].stops[1].check.status = .notFound
    let rig = rig(trip)
    rig.store.updateLocation(.denied)
    await settle(rig.store)

    #expect(rig.store.route.map(\.isDashed) == [false, true])
    #expect(rig.store.route.map(\.label) == [nil, "Couldn't check position"])
  }

  @Test func switchingModeDrawsThatModeFromWhatIsAlreadyInHand() async {
    let rig = rig(trip())
    rig.store.updateLocation(.denied)
    await settle(rig.store)
    let calls = await rig.directions.calls.count

    rig.store.setMode(.car)
    #expect(rig.store.route.allSatisfy { $0.route != nil })
    await settle(rig.store)
    #expect(await rig.directions.calls.count == calls)
  }

  // MARK: Start

  @Test func startAndModeAreKeptPerTripDay() async {
    let first = rig(trip())
    first.store.updateLocation(.denied)
    first.store.setMode(.bike)
    first.store.setOrigin(.stop(id: "b"))
    #expect(first.store.origin?.isExplicit == true)
    // The route begins at b and does not visit it twice.
    #expect(first.store.plan.map(\.toStopID) == ["a", "c"])
    #expect(first.store.plan.first?.fromStopID == "b")

    let again = rig(trip(), like: first)
    #expect(again.store.mode == .bike)
    #expect(again.store.chosenOrigin == .stop(id: "b"))

    // Back to the default.
    again.store.setOrigin(nil)
    again.store.updateLocation(.denied)
    #expect(again.store.origin?.choice == .hotel)
    #expect(rig(trip(), like: first).store.chosenOrigin == nil)
  }

  @Test func aStoredStartThatWasRemovedFallsBackToTheDefault() {
    let first = rig(trip())
    first.store.setOrigin(.stop(id: "c"))

    let without = rig(trip(["a", "b"]), like: first)
    without.store.updateLocation(.denied)
    #expect(without.store.chosenOrigin == .stop(id: "c"))
    #expect(without.store.origin?.choice == .hotel)
    #expect(without.store.origin?.isExplicit == false)
  }

  @Test func explicitMyLocationSaysWhyWhenItIsNotUsed() {
    let rig = rig(trip())
    rig.store.setOrigin(.myLocation)
    #expect(rig.store.origin?.fallback == .locating)
    rig.store.updateLocation(.denied)
    #expect(rig.store.origin?.fallback == .denied)
    rig.store.updateLocation(.at(latitude: 41.1496, longitude: -8.6109))
    #expect(rig.store.origin?.fallback == .farAway)
    #expect(rig.store.origin?.choice == .hotel)
  }

  @Test func anotherDayHasItsOwnStartAndMode() {
    var trip = trip()
    trip.days.append(Fixtures.day("d2", [Fixtures.stop("x"), Fixtures.stop("y", north: 1)], number: 2))
    let rig = rig(trip)
    rig.store.updateLocation(.denied)
    rig.store.setMode(.car)

    rig.store.select(dayID: "d2")
    #expect(rig.store.mode == .walk)
    #expect(rig.store.stops.map(\.id) == ["x", "y"])
    rig.store.select(dayID: "d1")
    #expect(rig.store.mode == .car)
    rig.store.select(dayID: "missing")
    #expect(rig.store.dayID == "d1")
  }

  // MARK: Order

  @Test func leavingFlushesTheSaveAndAStopCanMoveToAnotherDay() async {
    var trip = trip()
    trip.days.append(Fixtures.day("d2", [Fixtures.stop("x")], number: 2))
    let rig = rig(trip)
    rig.store.move(fromOffsets: IndexSet(integer: 0), toOffset: 3)
    #expect(rig.store.stops.map(\.id) == ["b", "c", "a"])
    rig.store.moveStop("b", toDayID: "d2")
    #expect(rig.store.stops.map(\.id) == ["c", "a"])

    await rig.store.leave()
    #expect(await rig.server.saveCalls == ["reorder:d1:b,c,a:v1", "move:b->d2@1:v2"])
    #expect(rig.store.notice == nil)
  }

  @Test func aFailedSaveIsSaidAndCleared() async {
    let rig = rig(trip())
    await rig.server.failNextSaves([down])
    rig.store.drop(stopID: "a", toIndex: 2)
    await rig.store.leave()
    #expect(rig.store.notice == ReorderQueue.failedNotice)
    #expect(rig.store.stops.map(\.id) == ["a", "b", "c"])
    rig.store.clearNotice()
    #expect(rig.store.notice == nil)
  }

  @Test func reorderingIsOffWhileOfflineAndForAnyoneButTheOwner() async {
    let offline = rig(trip())
    offline.store.setOffline(true)
    #expect(!offline.store.canReorder)
    offline.store.drop(stopID: "a", toIndex: 2)
    #expect(offline.store.stops.map(\.id) == ["a", "b", "c"])

    var shared = trip()
    shared.owner.id = "someone-else"
    shared.viewerRole = .viewer
    let viewer = rig(shared)
    viewer.store.updateLocation(.denied)
    #expect(!viewer.store.canEdit)
    viewer.store.drop(stopID: "a", toIndex: 2)
    await viewer.store.mark(stopID: "a", .done)
    #expect(viewer.store.stops.map(\.id) == ["a", "b", "c"])
    #expect(viewer.store.stops[0].status == .open)
    #expect(await viewer.marks.sent.isEmpty)
    // The same route, read only.
    #expect(viewer.store.plan.map(\.toStopID) == ["a", "b", "c"])
  }

  @Test func draggingAmongTheOpenStopsSavesTheWholeDaysOrder() async {
    var trip = trip(["a", "x", "b", "c"])
    trip.days[0].stops[1].status = .done
    let rig = rig(trip)
    #expect(rig.store.openStops.map(\.id) == ["a", "b", "c"])
    #expect(rig.store.foldedStops.map(\.id) == ["x"])

    // The third open row is dragged to the top.
    rig.store.moveOpen(fromOffsets: IndexSet(integer: 2), toOffset: 0)
    #expect(rig.store.stops.map(\.id) == ["c", "a", "x", "b"])
    await rig.store.leave()
    #expect(await rig.server.saveCalls == ["reorder:d1:c,a,x,b:v1"])
  }

  @Test func removingAStopJoinsItsNeighboursAndIsOffWhileOffline() async {
    let rig = rig(trip())
    rig.store.updateLocation(.denied)
    rig.store.remove(stopID: "b")
    #expect(rig.store.stops.map(\.id) == ["a", "c"])
    #expect(rig.store.plan.map(\.toStopID) == ["a", "c"])
    #expect(rig.store.plan.last?.fromStopID == "a")

    await rig.store.leave()
    #expect(await rig.server.saveCalls == ["remove:b:v1"])

    rig.store.setOffline(true)
    rig.store.remove(stopID: "a")
    rig.store.add(Fixtures.stop("X", north: 5))
    #expect(rig.store.stops.map(\.id) == ["a", "c"])
  }

  @Test func anAddedStopJoinsTheRouteAndCannotBeTickedUntilTheServerNamesIt() async throws {
    let rig = rig(trip())
    rig.store.updateLocation(.denied)
    await rig.server.saves.hold()
    rig.store.add(Fixtures.stop("X", north: 5))
    let added = try #require(rig.store.stops.last)
    #expect(ReorderQueue.isBeingAdded(added.id))
    #expect(rig.store.plan.map(\.toStopID) == ["a", "b", "c", added.id])

    await rig.store.mark(stopID: added.id, .done)
    #expect(rig.store.stops.last?.status == .open)
    #expect(await rig.marks.sent.isEmpty)

    await rig.server.saves.open()
    await rig.store.leave()
    #expect(rig.store.stops.map(\.id) == ["a", "b", "c", "x"])
  }

  // MARK: Modes

  @Test func bikeIsNotOfferedWhereThereAreNoCyclingRoutesAndIsNotAskedAgain() async {
    let rig = rig(trip())
    await rig.directions.failMode(.bike)
    rig.store.updateLocation(.denied)
    #expect(rig.store.modes == TravelMode.allCases)
    await settle(rig.store)

    #expect(rig.store.hasNoCycling)
    #expect(rig.store.modes == [.walk, .car, .transit])
    let asked = await rig.directions.count(.bike)

    rig.store.drop(stopID: "c", toIndex: 0)
    await rig.store.leave()
    await settle(rig.store)
    #expect(await rig.directions.count(.bike) == asked)
  }

  @Test func anOfflinePhoneDoesNotReadAsNoCycling() async {
    let rig = rig(trip())
    await rig.directions.failAlways(.failed)
    rig.store.updateLocation(.denied)
    await settle(rig.store)
    #expect(!rig.store.hasNoCycling)
    #expect(rig.store.modes == TravelMode.allCases)
  }

  @Test func aDayKeptOnBikeFallsBackToWalkWhereThereIsNoCycling() async {
    let first = rig(trip())
    first.preferences.save(LiveDayPreference(origin: nil, mode: .bike), tripID: "t1", dayID: "d1")
    let rig = rig(trip(), like: first)
    #expect(rig.store.mode == .bike)
    await rig.directions.failMode(.bike)
    rig.store.updateLocation(.denied)
    await settle(rig.store)

    #expect(rig.store.mode == .walk)
    #expect(rig.store.route.allSatisfy { $0.route?.isEstimate == false })
    // What the traveller chose is kept for a place that has cycling.
    #expect(rig.preferences.preference(tripID: "t1", dayID: "d1").mode == .bike)
  }

  // MARK: Ticks

  @Test func aTickShowsAtOnceIsKeptOnThePhoneAndLeavesTheRoute() async {
    let rig = rig(trip())
    rig.store.updateLocation(.denied)
    await rig.marks.gate.hold()

    let ticking = Task { await rig.store.mark(stopID: "a", .done) }
    await rig.marks.gate.arrived(1)
    // Before the server has said anything.
    #expect(rig.store.stops[0].status == .done)
    #expect(rig.store.plan.map(\.toStopID) == ["b", "c"])
    #expect(rig.outbox.marks(accountID: "me", tripID: "t1").map(\.stopID) == ["a"])

    await rig.marks.gate.open()
    await ticking.value
    #expect(await rig.marks.sent.map(\.status) == [.done])
    #expect(rig.outbox.marks(accountID: "me", tripID: "t1").isEmpty)
    #expect(rig.store.lastMark?.pointsAwarded == 10)
    #expect(rig.store.stops[0].status == .done)
    #expect(rig.store.notice == nil)
  }

  @Test func aTickMadeWhileAnotherIsInFlightKeepsItsAnswer() async {
    let rig = rig(trip())
    await rig.marks.gate.hold()
    let first = Task { await rig.store.mark(stopID: "a", .skipped) }
    await rig.marks.gate.arrived(1)
    let second = Task { await rig.store.mark(stopID: "b", .done) }
    #expect(await Support.eventually { rig.outbox.marks(accountID: "me", tripID: "t1").count == 2 })

    await rig.marks.gate.open()
    await first.value
    await second.value
    // Sent once each, in order, and the last answer is the done stop's.
    #expect(await rig.marks.sent.map(\.stopID) == ["a", "b"])
    #expect(rig.store.lastMark?.pointsAwarded == 10)
    #expect(rig.store.stops.map(\.status) == [.skipped, .done, .open])
    #expect(rig.outbox.marks(accountID: "me", tripID: "t1").isEmpty)
  }

  @Test func startDrawsTheFirstRouteAndSendsKeptTicks() async {
    let first = rig(trip())
    await first.marks.failAlways(down)
    await first.store.mark(stopID: "a", .done)

    let again = rig(trip(), like: first)
    await again.marks.failAlways(nil)
    #expect(again.store.route.allSatisfy { $0.route == nil })
    await again.store.start()
    await settle(again.store)
    #expect(await again.marks.sent.map(\.stopID) == ["a"])
    #expect(again.store.route.allSatisfy { $0.route != nil })
    #expect(!again.store.route.isEmpty)
  }

  @Test func aReloadThatAnswersEndsOfflineAndSendsKeptTicks() async {
    let rig = rig(trip())
    await rig.marks.failAlways(down)
    await rig.store.mark(stopID: "a", .done)
    #expect(rig.store.isOffline)
    #expect(!rig.store.canReorder)

    // A reload that fails changes nothing.
    await rig.server.failNextGets([down])
    await rig.store.reload()
    #expect(rig.store.isOffline)

    await rig.marks.failAlways(nil)
    await rig.store.reload()
    #expect(!rig.store.isOffline)
    #expect(rig.store.canReorder)
    #expect(await rig.marks.sent.map(\.stopID) == ["a"])
    #expect(rig.store.stops[0].status == .done)
  }

  @Test func anOfflineTickIsKeptAndSentLaterLastStateWins() async {
    let rig = rig(trip())
    await rig.marks.failAlways(down)
    await rig.store.mark(stopID: "a", .done)
    await rig.store.mark(stopID: "b", .done)
    await rig.store.mark(stopID: "a", .skipped)

    #expect(rig.store.stops.map(\.status) == [.skipped, .done, .open])
    #expect(rig.store.isOffline)
    #expect(!rig.store.canReorder)
    #expect(rig.store.notice == nil)
    #expect(rig.outbox.marks(accountID: "me", tripID: "t1").count == 2)

    await rig.marks.failAlways(nil)
    await rig.store.flushTicks()
    let sent = await rig.marks.sent
    #expect(sent.count == 2)
    #expect(sent.first { $0.stopID == "a" }?.status == .skipped)
    #expect(rig.outbox.marks(accountID: "me", tripID: "t1").isEmpty)
    #expect(!rig.store.isOffline)
    #expect(rig.store.stops.map(\.status) == [.skipped, .done, .open])
  }

  @Test func aRefusedTickIsTakenBackAndSaid() async {
    let rig = rig(trip())
    rig.store.updateLocation(.denied)
    await rig.marks.failNext([TripRPCError(code: .permissionDenied, message: "not yours")])
    await rig.store.mark(stopID: "a", .done)

    #expect(rig.store.stops[0].status == .open)
    #expect(rig.store.notice == "Couldn't update A. It is back as it was.")
    #expect(rig.outbox.marks(accountID: "me", tripID: "t1").isEmpty)
    #expect(!rig.store.isOffline)
    #expect(rig.store.plan.map(\.toStopID) == ["a", "b", "c"])
  }

  @Test func aRefusedTickGoesBackToTheLastOneTheServerTook() async {
    let rig = rig(trip())
    await rig.store.mark(stopID: "a", .done)
    await rig.marks.failNext([TripRPCError(code: .internalError, message: "no")])
    await rig.store.mark(stopID: "a", .skipped)
    #expect(rig.store.stops[0].status == .done)
  }

  @Test func ticksKeptFromAnEarlierRunShowAndGoOutOnTheNextFlush() async {
    let first = rig(trip())
    await first.marks.failAlways(down)
    await first.store.mark(stopID: "b", .done)

    // The app was killed; a new screen opens on the same phone.
    let again = rig(trip(), like: first)
    #expect(again.store.stops.map(\.status) == [.open, .done, .open])
    await again.marks.failAlways(nil)
    await again.store.flushTicks()
    #expect(await again.marks.sent.map(\.stopID) == ["b"])
    #expect(again.store.stops[1].status == .done)
  }

  @Test func aReorderAnswerDoesNotUntickAStop() async {
    let rig = rig(trip())
    await rig.store.mark(stopID: "a", .done)
    // The trip the reorder answers with still says a is open.
    rig.store.drop(stopID: "c", toIndex: 0)
    await rig.store.leave()
    #expect(rig.store.stops.map(\.id) == ["c", "a", "b"])
    #expect(rig.store.stops[1].status == .done)

    // A reload brings the server's own word for it.
    await rig.server.editElsewhere { $0.days[0].stops[1].status = .done }
    await rig.store.reload()
    #expect(rig.store.stops[1].status == .done)
    #expect(rig.store.queue.server.version == 3)
  }

  @Test func allStopsDoneLeavesNoRouteAndNothingToHandOff() async {
    let rig = rig(trip(["a", "b"]))
    rig.store.updateLocation(.denied)
    await rig.store.mark(stopID: "a", .done)
    await rig.store.mark(stopID: "b", .skipped)
    await settle(rig.store)

    #expect(rig.store.model?.isAllDone == true)
    #expect(rig.store.stops.count == 2)
    #expect(rig.store.plan.isEmpty)
    #expect(rig.store.route.isEmpty)
    #expect(rig.store.totals(for: .walk) == nil)
    #expect(rig.store.googleLink(surface: .app) == nil)
    #expect(rig.store.appleRoute() == nil)

    // Re-opening one brings the route back.
    await rig.store.mark(stopID: "b", .open)
    #expect(rig.store.plan.map(\.toStopID) == ["b"])
    #expect(await rig.marks.sent.map(\.status) == [.done, .skipped, .open])
  }

  // MARK: Hand-off

  @Test func handsTheRestOfTheDayToAMapsApp() async throws {
    let rig = rig(trip())
    rig.store.updateLocation(.denied)
    await rig.store.mark(stopID: "a", .done)

    let link = try #require(rig.store.googleLink(surface: .mobileBrowser))
    #expect(link.stopsSent == 2)
    #expect(link.url.absoluteString.contains("&origin="))
    #expect(rig.store.appleRoute()?.destination.name == "B")
    #expect(rig.store.appleRoute()?.origin?.name == "Hotel Lisbon")
  }
}

// MARK: - Moving

extension LiveDayStoreTests {
  @Test func movingRefetchesOnlyTheFirstLegAndOnlyAfterSeventyFiveMetres() async {
    let rig = rig(trip(["a", "b"]))
    // 1.1 km south of a.
    rig.store.updateLocation(.at(latitude: 38.7000, longitude: -9.1400))
    await settle(rig.store)
    rig.clock.advance(30)
    #expect(rig.store.origin?.isMyLocation == true)
    #expect(await rig.directions.count(.walk) == 2)

    // About 50 m on: the dot moves, the route does not.
    rig.store.updateLocation(.at(latitude: 38.70045, longitude: -9.1400))
    await settle(rig.store)
    #expect(rig.store.location == .at(latitude: 38.70045, longitude: -9.1400))
    #expect(rig.store.origin?.latitude == 38.7000)
    #expect(await rig.directions.count(.walk) == 2)

    // About 100 m from where the first leg was computed: that leg alone.
    rig.store.updateLocation(.at(latitude: 38.7009, longitude: -9.1400))
    await rig.store.followTask?.value
    #expect(rig.store.origin?.latitude == 38.7009)
    #expect(await rig.directions.count(.walk) == 3)
  }

  @Test func movingAsksInTheSelectedModeAloneAndThatModesTotalFollows() async {
    let rig = rig(trip(["a", "b"]))
    rig.store.updateLocation(.at(latitude: 38.7000, longitude: -9.1400))
    await settle(rig.store)
    #expect(await rig.directions.count(.car) == 2)

    rig.clock.advance(30)
    rig.store.updateLocation(.at(latitude: 38.7009, longitude: -9.1400))
    await rig.store.followTask?.value
    await settle(rig.store)
    #expect(await rig.directions.count(.walk) == 3)
    for mode in [TravelMode.bike, .car, .transit] {
      #expect(await rig.directions.count(mode) == 2)
      // Not blank: the total it had stays.
      #expect(rig.store.totals(for: mode) != nil)
    }

    // Picking a mode looks at its first leg again, and at no other mode's.
    rig.store.setMode(.car)
    await settle(rig.store)
    #expect(await rig.directions.count(.car) == 3)
    #expect(await rig.directions.count(.bike) == 2)
    #expect(rig.store.route.allSatisfy { $0.route?.isEstimate == false })

    // A reorder refreshes every total: hotel-free route, so b first, then a.
    rig.store.drop(stopID: "b", toIndex: 0)
    await rig.store.leave()
    await settle(rig.store)
    #expect(await rig.directions.count(.bike) == 4)
  }

  @Test func movingAsksAtMostEveryThirtySecondsAndCatchesUpWhenThePhoneStops() async {
    let rig = rig(trip(["a", "b"]))
    rig.store.updateLocation(.at(latitude: 38.7000, longitude: -9.1400))
    await settle(rig.store)

    rig.clock.advance(10)
    rig.store.updateLocation(.at(latitude: 38.7009, longitude: -9.1400))
    // Further on before the wait is over, and then no more fixes.
    rig.store.updateLocation(.at(latitude: 38.7020, longitude: -9.1400))
    #expect(await Support.eventually { await rig.pause.asked == [.seconds(20)] })
    #expect(await rig.directions.count(.walk) == 2)

    let following = rig.store.followTask
    await rig.pause.fire(afterAsks: 1)
    await following?.value
    #expect(await rig.directions.count(.walk) == 3)
    #expect(rig.store.origin?.latitude == 38.7020)
  }

  @Test func aThrottledRouteShowsEstimatesAndIsAskedForAgainByItself() async {
    let rig = rig(trip(["a"]))
    await rig.directions.failNext([.throttled(after: 75)])
    rig.store.updateLocation(.denied)
    await rig.store.start()
    await settle(rig.store)
    #expect(rig.store.route.first?.route?.isEstimate == true)
    // Refused for now is not "no cycling here".
    #expect(!rig.store.hasNoCycling)
    #expect(await rig.pause.asked == [.seconds(75)])

    rig.clock.advance(75)
    await rig.pause.fire(afterAsks: 1)
    #expect(await Support.eventually { rig.store.route.first?.route?.isEstimate == false })
  }
}

// MARK: - Kept ticks

extension LiveDayStoreTests {
  @Test func aKeptTickIsNeitherShownToNorSentByAnotherAccount() async {
    let account = Account()
    let first = rig(trip(), account: account)
    await first.marks.failAlways(down)
    await first.store.mark(stopID: "a", .done)
    #expect(first.outbox.all(now: first.clock.now()).count == 1)

    // Signed out, and in as someone else, on the same phone and trip.
    account.id = "someone-else"
    await first.marks.failAlways(nil)
    let second = rig(trip(), like: first, account: account)
    #expect(second.store.stops.map(\.status) == [.open, .open, .open])
    await second.store.start()
    // Nor by the first account's screen, still winding down.
    await first.store.flushTicks()
    #expect(await second.marks.sent.isEmpty)

    // The first account again: shown, and sent.
    account.id = "me"
    let third = rig(trip(), like: first, account: account)
    #expect(third.store.stops.map(\.status) == [.done, .open, .open])
    await third.store.start()
    #expect(await third.marks.sent.map(\.stopID) == ["a"])
  }

  @Test func keptTicksAreTriedAgainWhileTheScreenIsOpenWithGrowingPauses() async {
    let rig = rig(trip())
    await rig.store.start()
    await rig.marks.failAlways(down)
    await rig.store.mark(stopID: "a", .done)
    #expect(await Support.eventually { await rig.pause.asked == [.seconds(5)] })

    await rig.pause.fire(afterAsks: 1)
    #expect(await Support.eventually { await rig.pause.asked == [.seconds(5), .seconds(10)] })
    #expect(rig.store.isOffline)

    // The server is back; nobody touches the phone.
    await rig.marks.failAlways(nil)
    await rig.pause.fire(afterAsks: 2)
    #expect(await Support.eventually { await rig.marks.sent.map(\.stopID) == ["a"] })
    #expect(await Support.eventually { !rig.store.isOffline })
    #expect(rig.outbox.all(now: rig.clock.now()).isEmpty)
    #expect(LiveDayStore.retryPause(after: 20) == .seconds(300))
  }

  @Test func nothingIsTriedAgainOnceTheScreenIsLeft() async {
    let rig = rig(trip())
    await rig.store.start()
    await rig.marks.failAlways(down)
    await rig.store.mark(stopID: "a", .done)
    #expect(await Support.eventually { await rig.pause.asked.count == 1 })
    await rig.store.leave()
    await rig.marks.failAlways(nil)
    await rig.pause.fire(afterAsks: 1)
    for _ in 0..<200 { await Task.yield() }
    #expect(await rig.marks.sent.isEmpty)
    #expect(rig.outbox.all(now: rig.clock.now()).count == 1)
  }

  @Test func aNewerChoiceOnAnotherScreenReplacesAKeptTick() async {
    let first = rig(trip())
    await first.marks.failAlways(down)
    await first.store.mark(stopID: "a", .done)

    // The same trip, open in another tab of the app, still without a network.
    let other = rig(trip(), like: first)
    other.clock.advance(60)
    await other.store.mark(stopID: "a", .skipped)

    await first.marks.failAlways(nil)
    await first.store.flushTicks()
    #expect(await first.marks.sent.map(\.status) == [.skipped])
    #expect(first.store.stops[0].status == .skipped)
  }

  @Test func comingBackToTheScreenReadsTheTripAgain() async {
    let rig = rig(trip())
    await rig.store.start()
    await rig.store.leave()
    await rig.server.editElsewhere { $0 = TripOrder.removing("b", from: $0) }
    await rig.store.start()
    #expect(rig.store.stops.map(\.id) == ["a", "c"])
  }

  @Test func aTickMadeElsewhereAfterAKeptOneReplacesIt() async {
    let rig = rig(trip())
    await rig.marks.failAlways(down)
    await rig.store.mark(stopID: "a", .done)
    let later = rig.clock.now().addingTimeInterval(60)
    await rig.server.editElsewhere {
      $0.days[0].stops[0].status = .skipped
      $0.days[0].stops[0].statusAt = .init(date: later)
    }
    await rig.marks.failAlways(nil)
    await rig.store.reload()
    #expect(rig.store.stops[0].status == .skipped)
    #expect(await rig.marks.sent.isEmpty)
    #expect(rig.outbox.all(now: rig.clock.now()).isEmpty)
  }

  @Test func aTickWithNobodySignedInIsRefusedAndNotKept() async {
    let account = Account()
    account.id = ""
    let rig = rig(trip(), account: account)
    await rig.store.mark(stopID: "a", .done)
    #expect(rig.store.stops[0].status == .open)
    #expect(rig.store.notice == LiveDayStore.signedOutNotice)
    #expect(rig.outbox.all(now: rig.clock.now()).isEmpty)
  }
}

extension LiveDayStoreTests {
  // MARK: Fix my day

  /// The server's answer to a fix: `b` skipped, one version on.
  private func fixed(_ fixID: String = "b", id: String = "t1") -> Loci_Trip_TripDraft {
    var next = trip()
    next.id = id
    next.version = 2
    if let index = next.days[0].stops.firstIndex(where: { $0.id == fixID }) { next.days[0].stops[index].status = .skipped }
    return next
  }

  @Test func aFixDropsAnUnsentTickOnAChangedStopAndKeepsTheOthers() async {
    let rig = rig(trip())
    await rig.marks.failAlways(down)
    await rig.store.mark(stopID: "b", .done)
    await rig.store.mark(stopID: "c", .done)
    #expect(rig.store.status(ofStop: "b") == .done)

    await rig.store.adoptFix(fixed(), changed: ["b"])
    #expect(rig.store.status(ofStop: "b") == .skipped)
    #expect(rig.outbox.marks(accountID: "me", tripID: "t1").map(\.stopID) == ["c"])
    #expect(rig.store.status(ofStop: "c") == .done)
  }

  @Test func aFixKeepsAConfirmedMarkOnAStopItDidNotChange() async {
    let rig = rig(trip())
    await rig.store.mark(stopID: "a", .done)
    #expect(rig.store.status(ofStop: "a") == .done)

    // The fix's trip still reads `a` as open: the server's copy is older than the tick.
    await rig.store.adoptFix(fixed(), changed: ["b"])
    #expect(rig.store.status(ofStop: "a") == .done)
    #expect(rig.store.status(ofStop: "b") == .skipped)
  }

  @Test func aFixForAnotherTripIsIgnored() async {
    let rig = rig(trip())
    await rig.marks.failAlways(down)
    await rig.store.mark(stopID: "b", .done)

    await rig.store.adoptFix(fixed(id: "other"), changed: ["b"])
    #expect(rig.store.status(ofStop: "b") == .done)
    #expect(rig.outbox.marks(accountID: "me", tripID: "t1").map(\.stopID) == ["b"])
    #expect(rig.store.queue.server.version == 1)
  }

  @Test func theFixHostReadsTheLiveServerTrip() async {
    let rig = rig(trip())
    let host = FixDayHost(store: rig.store)
    #expect(host.trip().version == 1)
    await rig.store.adoptFix(fixed(), changed: ["b"])
    #expect(host.trip().version == 2)
    #expect(host.tripID == "t1")
    #expect(host.dayID == "d1")
  }

  /// A walk's fix goes to the walk's day, even while the store shows another (I3).
  @Test func aWalksFixHostKeepsTheWalksDayWhileTheStoreShowsAnother() throws {
    var trip = trip()
    trip.days.append(Fixtures.day("d2", [Fixtures.stop("x"), Fixtures.stop("y", north: 1)], number: 2))
    let rig = rig(trip)
    rig.store.select(dayID: "d2")
    #expect(rig.store.dayID == "d2")

    let ticks = WalkTicks(store: rig.store, dayID: "d1", accountID: "me")
    let host = try #require(ticks.fixHost)
    #expect(host.dayID == "d1")
    #expect(host.day?.id == "d1")
    #expect(host.tripID == "t1")
    #expect(ticks.trip?().id == "t1")
    // The live day's own host still follows the day it shows.
    #expect(FixDayHost(store: rig.store).dayID == "d2")
  }

  /// A walk hands its store the trip an edit, fix or Undo wrote elsewhere (fix round 1).
  @Test func aWalksStoreAdoptsTheEditedTripAndKeepsItsUnsentTicks() async {
    let rig = rig(trip())
    await rig.store.mark(stopID: "a", .done)
    await rig.marks.failAlways(down)
    await rig.store.mark(stopID: "c", .done)
    let ticks = WalkTicks(store: rig.store, dayID: "d1", accountID: "me")

    // A version where b became b2 and a was opened again.
    var edited = trip(["a", "b2", "c"])
    edited.version = 2
    ticks.adopt?(edited)
    #expect(rig.store.queue.server.version == 2)
    #expect(rig.store.status(ofStop: "b2") == .open)
    #expect(rig.store.status(ofStop: "b") == nil)
    #expect(rig.store.status(ofStop: "a") == .open)
    #expect(rig.store.status(ofStop: "c") == .done)

    // An older copy, or another trip, changes nothing.
    var older = trip()
    older.version = 1
    rig.store.adoptEdited(older)
    var other = trip(["x"])
    other.id = "other"
    other.version = 9
    rig.store.adoptEdited(other)
    #expect(rig.store.queue.server.version == 2)
    #expect(rig.store.status(ofStop: "b2") == .open)
  }

  @Test func theFixFlushSavesTheReorderAndSendsKeptTicks() async {
    let rig = rig(trip())
    // A drop waits for its save; then a tick fails and is kept.
    await rig.server.saves.hold()
    rig.store.drop(stopID: "c", toIndex: 0)
    await rig.marks.failAlways(down)
    await rig.store.mark(stopID: "a", .done)
    #expect(rig.outbox.marks(accountID: "me", tripID: "t1").map(\.stopID) == ["a"])
    await rig.marks.failAlways(nil)
    await rig.server.saves.open()

    await rig.store.flushForFix()
    #expect(await rig.server.saveCalls.count == 1)
    #expect(Fixtures.order(await rig.server.trip) == ["c", "a", "b"])
    #expect(await rig.marks.sent.map(\.stopID) == ["a"])
    #expect(rig.outbox.marks(accountID: "me", tripID: "t1").isEmpty)
    // The base version the fix reads is the one after the save.
    #expect(FixDayHost(store: rig.store).trip().version == 2)
  }

  @Test func theFixFlushSendsNothingForAnotherAccount() async {
    let account = Account()
    let rig = rig(trip(), account: account)
    await rig.marks.failAlways(down)
    await rig.store.mark(stopID: "a", .done)
    await rig.marks.failAlways(nil)
    account.id = "someone-else"
    await rig.store.flushForFix()
    #expect(await rig.marks.sent.isEmpty)
  }
}
