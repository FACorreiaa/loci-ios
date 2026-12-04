import Connect
import CoreLocation
import Foundation
import LociConnectProto
import SwiftProtobuf
import Testing

@testable import loci

/// A ticked stop is one visit in the traveller's history. A server that files
/// the visit with the tick says so (`visit_recorded`), and the app then sends
/// no RecordVisit for that stop. A server from before that files none, and the
/// app's arrivals send RecordVisit as they always have. Where the phone was at
/// the tick travels with it.
@MainActor @Suite(.serialized) struct StopVisitTests {
  private typealias Fixtures = LiveDayFixtures

  /// RecordVisit, counted.
  @MainActor private final class Recorder {
    var visits: [(visit: SpotVisit, location: CLLocation)] = []
  }

  private struct Rig {
    let store: LiveDayStore
    let marks: FakeMarks
    let outbox: StopMarkOutbox
    let ledger: StopVisitLedger
    let recorder: Recorder
    let clock: FakeClock
    let defaults: UserDefaults
  }

  private func rig(like other: Rig? = nil) -> Rig {
    let defaults = other?.defaults ?? UserDefaults(suiteName: "stop-visits-\(UUID().uuidString)") ?? .standard
    let marks = other?.marks ?? FakeMarks()
    let clock = other?.clock ?? FakeClock()
    let outbox = StopMarkOutbox(defaults: defaults)
    let ledger = StopVisitLedger(defaults: defaults)
    let recorder = other?.recorder ?? Recorder()
    let trip = Self.trip
    let store = LiveDayStore(
      trip: trip,
      dayID: "d1",
      client: FakeTripServer(trip).client,
      marks: marks.client,
      cache: RouteLegCache(directions: FakeDirections().closure, pacing: .init(limit: 10_000)),
      preferences: OriginStore(defaults: defaults),
      outbox: outbox,
      ledger: ledger,
      accountID: { "me" },
      delay: { _ in },
      pause: { _ in await Task.yield() },
      now: { clock.now() }
    )
    return Rig(store: store, marks: marks, outbox: outbox, ledger: ledger, recorder: recorder, clock: clock, defaults: defaults)
  }

  /// Three stops of a saved trip, each with its place's id, as the server sends them.
  private static var trip: Loci_Trip_TripDraft {
    var trip = Fixtures.trip(stops: ["a", "b", "c"])
    for index in trip.days[0].stops.indices {
      trip.days[0].stops[index].poiID = "poi-\(trip.days[0].stops[index].id)"
    }
    return trip
  }

  /// A walk that reaches the stop: what StopWalk and the trip day's activity call.
  private func walk(_ rig: Rig, reaches visit: SpotVisit, at location: CLLocation) async {
    let recorder = rig.recorder
    let sending = ProgressReporter.arrived(visit, location: location, accountID: "me", ledger: rig.ledger) { visit, location in
      await MainActor.run { recorder.visits.append((visit, location)) }
      return 0
    }
    await sending?.value
  }

  /// A reading `metres` north of the stop.
  private func reading(_ rig: Rig, at stopID: String, metres: Double = 0, accuracy: Double = 12, age: TimeInterval = 20) -> CLLocation {
    let stop = rig.store.stops.first { $0.id == stopID }?.coordinate ?? CLLocationCoordinate2D()
    return CLLocation(
      coordinate: CLLocationCoordinate2D(latitude: stop.latitude + metres / 111_195, longitude: stop.longitude),
      altitude: 0,
      horizontalAccuracy: accuracy,
      verticalAccuracy: -1,
      timestamp: rig.clock.now().addingTimeInterval(-age)
    )
  }

  private func put(_ location: CLLocation, in rig: Rig) {
    let reading = LiveDayLocationClient.Reading.at(location)
    rig.store.updateLocation(reading.fix, reading: reading.location)
  }

  private let down = TripRPCError(code: .unavailable, message: "down")

  // MARK: Where the phone was

  @Test func aTickIsSentWithWhereThePhoneWas() async throws {
    let rig = rig()
    let location = reading(rig, at: "a", metres: 30)
    put(location, in: rig)
    await rig.store.mark(stopID: "a", .done)

    let mark = try #require(await rig.marks.sent.first)
    let request = StopMarkAPI.request(for: mark)
    #expect(request.hasDeviceLocation)
    #expect(request.deviceLocation.latitude == location.coordinate.latitude)
    #expect(request.deviceLocation.longitude == location.coordinate.longitude)
    #expect(request.deviceLocation.accuracyM == 12)
    #expect(abs(request.deviceLocation.observedAt.date.timeIntervalSince(location.timestamp)) < 0.001)
  }

  /// The screen's own location feed brings the reading to the store.
  @Test func theFeedHandsItsReadingsToTheTick() async throws {
    let rig = rig()
    let location = reading(rig, at: "a")
    let client = LiveDayLocationClient(
      access: { .granted },
      fixes: {
        AsyncStream { continuation in
          continuation.yield(.at(location))
          continuation.finish()
        }
      },
      request: { .granted }
    )
    await LiveDayLocation(client: client).follow(into: rig.store)
    await rig.store.mark(stopID: "a", .done)
    #expect(await rig.marks.sent.first?.fix?.observedAt == location.timestamp)
  }

  /// Ticked underground, sent from the hotel by the app started anew: it
  /// still says where and when the stop was seen.
  @Test func aKeptTickIsSentWithTheFixItWasMadeWith() async throws {
    let first = rig()
    await first.marks.failAlways(down)
    let there = reading(first, at: "a")
    put(there, in: first)
    await first.store.mark(stopID: "a", .done)

    first.clock.advance(6 * 3600)
    let later = rig(like: first)
    put(reading(later, at: "c", metres: 900), in: later)
    await first.marks.failAlways(nil)
    await later.store.flushTicks()

    let mark = try #require(await first.marks.sent.first)
    let request = StopMarkAPI.request(for: mark)
    #expect(request.deviceLocation.latitude == there.coordinate.latitude)
    #expect(abs(request.deviceLocation.observedAt.date.timeIntervalSince(there.timestamp)) < 0.001)
  }

  @Test func withNoFixFromTheMomentNoneIsSent() async {
    let rig = rig()
    put(reading(rig, at: "a", age: LiveDayStore.freshFix + 1), in: rig)
    await rig.store.mark(stopID: "a", .done)
    rig.store.updateLocation(.denied)
    await rig.store.mark(stopID: "b", .done)
    // The server would turn the whole tick away over a reading this bad.
    put(reading(rig, at: "c", accuracy: 20_000), in: rig)
    await rig.store.mark(stopID: "c", .done)

    let sent = await rig.marks.sent
    #expect(sent.map(\.stopID) == ["a", "b", "c"])
    #expect(sent.allSatisfy { !StopMarkAPI.request(for: $0).hasDeviceLocation })
  }

  @Test func onlyAStopMarkedDoneSaysWhereThePhoneWas() async {
    let rig = rig()
    put(reading(rig, at: "a"), in: rig)
    await rig.store.mark(stopID: "a", .skipped)
    await rig.store.mark(stopID: "a", .open)
    let sent = await rig.marks.sent
    #expect(sent.map(\.status) == [.skipped, .open])
    #expect(sent.allSatisfy { !StopMarkAPI.request(for: $0).hasDeviceLocation })
  }

  // MARK: One visit

  /// The visit an arrival at the stop sends, built as StopWalk builds it.
  private func arrival(_ rig: Rig, at stopID: String) throws -> SpotVisit {
    let walkDay = WalkDay.from(trip: rig.store.trip, day: try #require(rig.store.trip.days.first))
    let stop = try #require(walkDay.stops.first { $0.id == stopID })
    return SpotVisit(stop.poi, tripID: walkDay.tripID)
  }

  @Test func aServerThatFilesTheVisitIsSentNoRecordVisit() async throws {
    let rig = rig()
    await rig.marks.recordVisits()
    let location = reading(rig, at: "a")
    put(location, in: rig)
    await rig.store.mark(stopID: "a", .done)
    #expect(rig.recorder.visits.isEmpty)

    // Nor by the walk that gets there after the tick.
    await walk(rig, reaches: try arrival(rig, at: "a"), at: location)
    #expect(rig.recorder.visits.isEmpty)
  }

  /// An older server files no visit with a tick. The tick itself sends no
  /// RecordVisit, as before; the walk that reaches the stop still does.
  @Test func onAnOlderServerTheArrivalSendsRecordVisitAsBefore() async throws {
    let rig = rig()
    let location = reading(rig, at: "a", metres: 40)
    put(location, in: rig)
    await rig.store.mark(stopID: "a", .done)
    #expect(await rig.marks.sent.count == 1)
    #expect(rig.recorder.visits.isEmpty)

    let visit = try arrival(rig, at: "a")
    await walk(rig, reaches: visit, at: location)
    #expect(rig.recorder.visits.count == 1)
    #expect(rig.recorder.visits.first?.visit == visit)
  }

  /// The walk got there first: its RecordVisit went before any tick, and the
  /// tick adds none of its own.
  @Test func aStopTheWalkReachedSendsNothingMoreWhenTicked() async throws {
    let rig = rig()
    let location = reading(rig, at: "a")
    put(location, in: rig)
    await walk(rig, reaches: try arrival(rig, at: "a"), at: location)
    #expect(rig.recorder.visits.count == 1)
    await rig.store.mark(stopID: "a", .done)
    #expect(rig.recorder.visits.count == 1)
  }

  /// Ticked offline, answered after the app started anew by a server that
  /// files the visit: the walk there later sends none either.
  @Test func aKeptTickTheServerFiledLaterStillHoldsTheVisit() async throws {
    let first = rig()
    await first.marks.failAlways(down)
    let location = reading(first, at: "a")
    put(location, in: first)
    await first.store.mark(stopID: "a", .done)

    let later = rig(like: first)
    await first.marks.failAlways(nil)
    await first.marks.recordVisits()
    await later.store.flushTicks()
    #expect(await first.marks.sent.count == 1)

    await walk(later, reaches: try arrival(later, at: "a"), at: location)
    #expect(first.recorder.visits.isEmpty)
  }

  /// Reopening a stop takes the server's visit back, so a walk there counts again.
  @Test func aReopenedStopCanBeReachedAgain() async throws {
    let rig = rig()
    await rig.marks.recordVisits()
    let location = reading(rig, at: "a")
    put(location, in: rig)
    await rig.store.mark(stopID: "a", .done)
    await rig.store.mark(stopID: "a", .open)
    await walk(rig, reaches: try arrival(rig, at: "a"), at: location)
    #expect(rig.recorder.visits.count == 1)
  }

  /// StopWalk, the trip day's arrival fence and the tick each build the
  /// stop's visit themselves. They must name the same visit, or an arrival
  /// would send RecordVisit for a stop the server already filed.
  @Test func everyArrivalNamesTheVisitTheTickHeld() async throws {
    let rig = rig()
    await rig.marks.recordVisits()
    let location = reading(rig, at: "b")
    put(location, in: rig)
    await rig.store.mark(stopID: "b", .done)

    let trip = rig.store.trip
    let day = try #require(trip.days.first)
    let stop = try #require(day.stops.first { $0.id == "b" })
    let place = try #require(DayTimeline.place(of: stop))
    // As TripDayActivityController.arrived(at:) builds it.
    let fenced = SpotVisit(
      poiID: place.id,
      poiName: stop.name,
      cityName: trip.cityName,
      latitude: place.latitude,
      longitude: place.longitude,
      tripID: trip.id
    )
    await walk(rig, reaches: fenced, at: location)
    await walk(rig, reaches: try arrival(rig, at: "b"), at: location)
    #expect(rig.recorder.visits.isEmpty)
  }

  /// Nothing about arrivals at stops the server did not file changes: each
  /// one is sent, as before.
  @Test func arrivalsAtAStopTheServerDidNotFileAreSentAsBefore() async throws {
    let rig = rig()
    let location = reading(rig, at: "c")
    let visit = try arrival(rig, at: "c")
    await walk(rig, reaches: visit, at: location)
    await walk(rig, reaches: visit, at: location)
    #expect(rig.recorder.visits.count == 2)
  }

  @Test func theLedgerIsPerAccountTripAndDayAndForgets() {
    let rig = rig()
    let visit = SpotVisit(poiID: "p", poiName: "Sé", cityName: "Lisbon", latitude: 38.7, longitude: -9.1, tripID: "t1")
    let day = rig.clock.now()
    rig.ledger.hold(visit, accountID: "me", on: day, now: day)
    #expect(rig.ledger.isHeld(visit, accountID: "me", on: day, now: day))
    #expect(!rig.ledger.isHeld(visit, accountID: "you", on: day, now: day))
    #expect(!rig.ledger.isHeld(visit, accountID: "me", on: day.addingTimeInterval(2 * 86_400), now: day))
    var otherTrip = visit
    otherTrip.tripID = "t2"
    #expect(!rig.ledger.isHeld(otherTrip, accountID: "me", on: day, now: day))
    #expect(!rig.ledger.isHeld(visit, accountID: "me", on: day, now: day.addingTimeInterval(StopVisitLedger.keep + 1)))
    // Outside a trip nothing ticks a stop, so nothing is held there.
    var loose = visit
    loose.tripID = nil
    rig.ledger.hold(loose, accountID: "me", on: day, now: day)
    #expect(!rig.ledger.isHeld(loose, accountID: "me", on: day, now: day))
    // Reopened, on whichever day it was filed.
    rig.ledger.reopened(visit, accountID: "me", now: day)
    #expect(!rig.ledger.isHeld(visit, accountID: "me", on: day, now: day))
  }

  /// A tick kept by the version before this one has no visit in it, and is still sent.
  @Test func ticksKeptWithoutAVisitStillDecode() throws {
    let mark = StopMark(accountID: "me", tripID: "t1", dayID: "d1", stopID: "a", status: .done, markedAt: Date())
    let json = try JSONEncoder().encode([mark])
    #expect(String(bytes: json, encoding: .utf8)?.contains("visit") == false)
    #expect(try JSONDecoder().decode([StopMark].self, from: json) == [mark])
  }
}
