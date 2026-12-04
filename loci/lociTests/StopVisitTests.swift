import Connect
import CoreLocation
import Foundation
import LociConnectProto
import SwiftProtobuf
import Testing

@testable import loci

/// A ticked stop is one visit in the traveller's history, whoever files it:
/// the server with the tick, or the app with RecordVisit on a server that
/// files none. And where the phone was at the tick travels with it.
@MainActor @Suite(.serialized) struct StopVisitTests {
  private typealias Fixtures = LiveDayFixtures

  /// RecordVisit, counted.
  private final class Recorder {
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
    let trip = Fixtures.trip(stops: ["a", "b", "c"])
    let store = LiveDayStore(
      trip: trip,
      dayID: "d1",
      client: FakeTripServer(trip).client,
      marks: marks.client,
      cache: RouteLegCache(directions: FakeDirections().closure, pacing: .init(limit: 10_000)),
      preferences: OriginStore(defaults: defaults),
      outbox: outbox,
      ledger: ledger,
      recordVisit: { visit, location in
        // What the app does (`ProgressReporter.arrived`), up to the call itself.
        guard ledger.claim(visit, accountID: "me", on: location.timestamp, now: clock.now()) else { return }
        recorder.visits.append((visit, location))
      },
      accountID: { "me" },
      delay: { _ in },
      pause: { _ in await Task.yield() },
      now: { clock.now() }
    )
    return Rig(store: store, marks: marks, outbox: outbox, ledger: ledger, recorder: recorder, clock: clock, defaults: defaults)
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

  @Test func aServerThatFilesTheVisitIsSentNoRecordVisit() async throws {
    let rig = rig()
    await rig.marks.recordVisits()
    let location = reading(rig, at: "a")
    put(location, in: rig)
    await rig.store.mark(stopID: "a", .done)
    #expect(rig.recorder.visits.isEmpty)

    // Nor by the walk that gets there after the tick.
    let visit = try #require(await rig.marks.sent.first?.visit)
    await walk(rig, reaches: visit, at: location)
    #expect(rig.recorder.visits.isEmpty)
  }

  @Test func anOlderServerIsSentOneRecordVisit() async throws {
    let rig = rig()
    let location = reading(rig, at: "a", metres: 40)
    put(location, in: rig)
    await rig.store.mark(stopID: "a", .done)

    let recorded = try #require(rig.recorder.visits.first)
    #expect(recorded.visit.tripID == "t1")
    #expect(recorded.visit.cityName == "Lisbon")
    #expect(recorded.location.coordinate.latitude == location.coordinate.latitude)
    #expect(recorded.location.timestamp == location.timestamp)

    // Neither the walk nor a second tick sends another.
    await walk(rig, reaches: recorded.visit, at: location)
    await rig.store.mark(stopID: "a", .open)
    await rig.store.mark(stopID: "a", .done)
    #expect(rig.recorder.visits.count == 1)
  }

  @Test func aStopTheWalkReachedIsNotRecordedAgainByItsTick() async throws {
    let rig = rig()
    let location = reading(rig, at: "a")
    put(location, in: rig)
    let place = try #require(rig.store.stops.first?.place)
    await walk(rig, reaches: SpotVisit(place, tripID: "t1"), at: location)
    #expect(rig.recorder.visits.count == 1)
    await rig.store.mark(stopID: "a", .done)
    #expect(rig.recorder.visits.count == 1)
  }

  @Test func aKeptTickAnsweredByAnOlderServerIsRecordedOnce() async {
    let first = rig()
    await first.marks.failAlways(down)
    put(reading(first, at: "a"), in: first)
    await first.store.mark(stopID: "a", .done)
    #expect(first.recorder.visits.isEmpty)

    let later = rig(like: first)
    await first.marks.failAlways(nil)
    await later.store.flushTicks()
    #expect(first.recorder.visits.count == 1)
  }

  /// RecordVisit says the phone was there, which a stop ticked off at dinner was not.
  @Test func onAnOlderServerAStopTickedFromElsewhereIsNoVisit() async {
    let rig = rig()
    put(reading(rig, at: "a", metres: 400), in: rig)
    await rig.store.mark(stopID: "a", .done)
    put(reading(rig, at: "b", accuracy: 1500), in: rig)
    await rig.store.mark(stopID: "b", .done)
    rig.store.updateLocation(.denied)
    await rig.store.mark(stopID: "c", .done)
    #expect(await rig.marks.sent.count == 3)
    #expect(rig.recorder.visits.isEmpty)
  }

  /// Reopening a stop takes the server's visit back, so a walk there counts again.
  @Test func aReopenedStopCanBeReachedAgain() async throws {
    let rig = rig()
    await rig.marks.recordVisits()
    let location = reading(rig, at: "a")
    put(location, in: rig)
    await rig.store.mark(stopID: "a", .done)
    await rig.store.mark(stopID: "a", .open)
    let visit = try #require(await rig.marks.sent.first?.visit)
    await walk(rig, reaches: visit, at: location)
    #expect(rig.recorder.visits.count == 1)
  }

  @Test func theLedgerIsPerAccountAndDayAndForgets() {
    let rig = rig()
    let visit = SpotVisit(poiID: "p", poiName: "Sé", cityName: "Lisbon", latitude: 38.7, longitude: -9.1, tripID: "t1")
    let day = rig.clock.now()
    #expect(rig.ledger.claim(visit, accountID: "me", on: day, now: day))
    #expect(!rig.ledger.claim(visit, accountID: "me", on: day, now: day))
    #expect(rig.ledger.claim(visit, accountID: "you", on: day, now: day))
    #expect(rig.ledger.claim(visit, accountID: "me", on: day.addingTimeInterval(2 * 86_400), now: day))
    #expect(rig.ledger.claim(visit, accountID: "me", on: day, now: day.addingTimeInterval(StopVisitLedger.keep + 1)))
    // Outside a trip nothing ticks a stop, so every arrival counts, as before.
    var loose = visit
    loose.tripID = nil
    #expect(rig.ledger.claim(loose, accountID: "me", on: day, now: day))
    #expect(rig.ledger.claim(loose, accountID: "me", on: day, now: day))
  }

  @Test func aVisitThatCouldNotBeRecordedIsTriedAgain() async {
    let rig = rig()
    let visit = SpotVisit(poiID: "", poiName: "Sé", cityName: "Lisbon", latitude: 38.7, longitude: -9.1, tripID: "t1")
    let location = CLLocation(latitude: 38.7, longitude: -9.1)
    let failing = ProgressReporter.arrived(visit, location: location, accountID: "me", ledger: rig.ledger) { _, _ in
      throw URLError(.notConnectedToInternet)
    }
    await failing?.value
    await walk(rig, reaches: visit, at: location)
    #expect(rig.recorder.visits.count == 1)
  }

  /// A tick kept by the version before this one has no visit in it, and is still sent.
  @Test func ticksKeptWithoutAVisitStillDecode() throws {
    let mark = StopMark(accountID: "me", tripID: "t1", dayID: "d1", stopID: "a", status: .done, markedAt: Date())
    let json = try JSONEncoder().encode([mark])
    #expect(String(bytes: json, encoding: .utf8)?.contains("visit") == false)
    #expect(try JSONDecoder().decode([StopMark].self, from: json) == [mark])
  }
}
