import CoreLocation
import Foundation
import Testing

@testable import loci

struct RouteLegCacheTests {
  private let a = CLLocationCoordinate2D(latitude: 38.7100, longitude: -9.1400)
  private let b = CLLocationCoordinate2D(latitude: 38.7200, longitude: -9.1400)

  private func point(_ index: Int) -> CLLocationCoordinate2D {
    CLLocationCoordinate2D(latitude: 38.7100 + Double(index) / 100, longitude: -9.1400)
  }

  private func cache(_ directions: FakeDirections, clock: FakeClock = FakeClock(), pacing: RouteLegCache.Pacing = .init()) -> RouteLegCache {
    RouteLegCache(directions: directions.closure, pacing: pacing, now: { clock.now() }, sleep: { clock.sleep($0) })
  }

  @Test func aLegIsFetchedOncePerFromToAndMode() async {
    let directions = FakeDirections()
    let cache = cache(directions)

    let first = await cache.leg(from: a, to: b, mode: .walk)
    let again = await cache.leg(from: a, to: b, mode: .walk)
    // Float noise under a metre is the same leg.
    _ = await cache.leg(from: CLLocationCoordinate2D(latitude: 38.710001, longitude: -9.140001), to: b, mode: .walk)
    #expect(first == again)
    #expect(!first.isEstimate)
    #expect(await directions.calls.count == 1)

    _ = await cache.leg(from: a, to: b, mode: .car)
    _ = await cache.leg(from: b, to: a, mode: .walk)
    #expect(await directions.calls.count == 3)
    #expect(await cache.cached(LegKey(from: a, to: b, mode: .walk)) == first)
  }

  @Test func callersShareAFetchInFlight() async {
    let directions = FakeDirections()
    await directions.gate.hold()
    let cache = cache(directions)

    let one = Task { await cache.leg(from: a, to: b, mode: .walk) }
    await directions.gate.arrived(1)
    let two = Task { await cache.leg(from: a, to: b, mode: .walk) }
    let three = Task { await cache.leg(from: a, to: b, mode: .walk) }
    // Give the late callers every chance to ask for themselves.
    for _ in 0..<200 { await Task.yield() }
    #expect(await directions.calls.count == 1)

    await directions.gate.open()
    let answers = [await one.value, await two.value, await three.value]
    #expect(answers.allSatisfy { $0 == answers[0] && !$0.isEstimate })
    #expect(await directions.calls.count == 1)
  }

  @Test func aCallerGivingUpDoesNotTakeTheAnswerFromTheOthers() async {
    let directions = FakeDirections()
    await directions.gate.hold()
    let cache = cache(directions)

    let quitter = Task { await cache.leg(from: a, to: b, mode: .walk) }
    await directions.gate.arrived(1)
    let patient = Task { await cache.leg(from: a, to: b, mode: .walk) }
    quitter.cancel()
    await directions.gate.open()

    let answer = await patient.value
    #expect(!answer.isEstimate)
    #expect(await directions.calls.count == 1)
  }

  @Test func aFailedLegIsAnEstimateAndIsNotKept() async throws {
    let directions = FakeDirections()
    await directions.failNext([.failed])
    let cache = cache(directions)

    let estimate = await cache.leg(from: a, to: b, mode: .walk)
    #expect(estimate.isEstimate)
    #expect(estimate == RouteEstimate.leg(from: a, to: b, mode: .walk))
    #expect(await cache.cached(LegKey(from: a, to: b, mode: .walk)) == nil)

    // The next ask tries the provider again, and gets the real thing.
    let real = await cache.leg(from: a, to: b, mode: .walk)
    #expect(!real.isEstimate)
    #expect(await directions.calls.count == 2)
  }

  @Test func staysUnderTheBudgetPerWindow() async {
    let directions = FakeDirections()
    let clock = FakeClock()
    let cache = cache(directions, clock: clock, pacing: .init(limit: 3, window: 60))

    for index in 1...3 { _ = await cache.leg(from: a, to: point(index), mode: .walk) }
    #expect(clock.slept.isEmpty)

    // The fourth waits for the window to pass; the fifth then has room.
    clock.advance(10)
    _ = await cache.leg(from: a, to: point(4), mode: .walk)
    _ = await cache.leg(from: a, to: point(5), mode: .walk)
    #expect(clock.slept == [50])
    #expect(await directions.calls.count == 5)

    // Cached legs cost nothing.
    _ = await cache.leg(from: a, to: point(1), mode: .walk)
    #expect(clock.slept == [50])
  }

  @Test func aThrottledLegIsAnEstimateAtOnceAndNothingIsAskedForAMinute() async {
    let directions = FakeDirections()
    await directions.failNext([.throttled()])
    let clock = FakeClock()
    let cache = cache(directions, clock: clock)

    let leg = await cache.leg(from: a, to: b, mode: .walk)
    #expect(leg.isEstimate)
    #expect(await cache.cached(LegKey(from: a, to: b, mode: .walk)) == nil)
    #expect(await cache.throttleWait() == 60)

    // Nobody is kept waiting, and nothing is sent.
    clock.advance(59)
    #expect(await cache.leg(from: a, to: b, mode: .car).isEstimate)
    #expect(await directions.calls.count == 1)
    #expect(clock.slept.isEmpty)

    clock.advance(1)
    #expect(await cache.throttleWait() == nil)
    #expect(await !cache.leg(from: a, to: b, mode: .walk).isEstimate)
    #expect(await directions.calls.count == 2)
  }

  @Test func theProvidersOwnWaitCountsWhenItIsLonger() async {
    let directions = FakeDirections()
    await directions.failNext([.throttled(after: 90)])
    let clock = FakeClock()
    let cache = cache(directions, clock: clock)
    _ = await cache.leg(from: a, to: b, mode: .car)
    #expect(await cache.throttleWait() == 90)
  }

  @Test func readsHowLongMapKitSaysToWait() {
    #expect(RouteLegCache.throttleSeconds(in: ["MKErrorGEOErrorUserInfo": ["timeUntilReset": 73]]) == 73)
    #expect(RouteLegCache.throttleSeconds(in: ["timeUntilReset": 12]) == 12)
    #expect(RouteLegCache.throttleSeconds(in: [:]) == 0)
  }
}
