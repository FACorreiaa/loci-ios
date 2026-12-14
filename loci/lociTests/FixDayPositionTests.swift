import CoreLocation
import Foundation
import LociConnectProto
import Synchronization
import Testing

@testable import loci

/// What a stubbed `fetch` saw and what it threw, so a revoked permission and a
/// timeout stay distinguishable even though both end as "no position".
private final class FetchLog: Sendable {
  private let state = Mutex<(timeouts: [Duration], thrown: [String])>(([], []))

  var timeouts: [Duration] { state.withLock { $0.timeouts } }
  var thrown: [String] { state.withLock { $0.thrown } }

  func record(_ timeout: Duration) { state.withLock { $0.timeouts.append(timeout) } }
  func record(thrown name: String) { state.withLock { $0.thrown.append(name) } }
}

@MainActor
struct FixDayPositionTests {
  private let now = Date(timeIntervalSince1970: 1_800_000_000)
  private let here = CLLocationCoordinate2D(latitude: 38.7223, longitude: -9.1393)
  private let there = CLLocationCoordinate2D(latitude: 41.1579, longitude: -8.6291)

  private func reading(secondsOld: TimeInterval) -> CLLocation {
    CLLocation(
      coordinate: here,
      altitude: 0,
      horizontalAccuracy: 10,
      verticalAccuracy: -1,
      timestamp: now.addingTimeInterval(-secondsOld)
    )
  }

  private func position(
    _ access: LocationAccess,
    log: FetchLog,
    fetch: @escaping @Sendable () throws -> CLLocationCoordinate2D
  ) -> FixDayPosition {
    FixDayPosition(
      access: { access },
      fetch: { timeout in
        log.record(timeout)
        do {
          return try fetch()
        } catch {
          log.record(thrown: String(describing: error))
          throw error
        }
      }
    )
  }

  @Test func withoutGrantedAccessNothingIsFetched() async {
    for access in [LocationAccess.undetermined, .denied] {
      let log = FetchLog()
      let sut = FixDayPosition(
        access: { access },
        fetch: { _ in
          Issue.record("fetch must not run without granted access (\(access))")
          log.record(.zero)
          return CLLocationCoordinate2D(latitude: 0, longitude: 0)
        }
      )
      let result = await sut.read(recent: nil, now: now)
      #expect(result == nil)
      #expect(log.timeouts.isEmpty)
    }
  }

  @Test func aReadingUnderAMinuteOldIsUsedAsIs() async {
    let log = FetchLog()
    let sut = position(.granted, log: log) { there }
    let result = await sut.read(recent: reading(secondsOld: 30), now: now)
    #expect(result?.latitude == here.latitude)
    #expect(result?.longitude == here.longitude)
    #expect(log.timeouts.isEmpty)
  }

  @Test func anOlderReadingFallsBackToOneFetchOfThreeSeconds() async {
    let log = FetchLog()
    let sut = position(.granted, log: log) { there }
    let result = await sut.read(recent: reading(secondsOld: 120), now: now)
    #expect(result?.latitude == there.latitude)
    #expect(result?.longitude == there.longitude)
    #expect(log.timeouts == [.seconds(3)])
  }

  @Test func noReadingAtAllFetchesOnceWhenGranted() async {
    let log = FetchLog()
    let sut = position(.granted, log: log) { there }
    let result = await sut.read(recent: nil, now: now)
    #expect(result?.latitude == there.latitude)
    #expect(log.timeouts == [.seconds(3)])
  }

  @Test func aTimedOutFetchIsNoPosition() async {
    let log = FetchLog()
    let sut = position(.granted, log: log) { throw CurrentLocation.Failure.unavailable }
    let result = await sut.read(recent: nil, now: now)
    #expect(result == nil)
    #expect(log.timeouts == [.seconds(3)])
    #expect(log.thrown == [String(describing: CurrentLocation.Failure.unavailable)])
  }

  @Test func aPermissionRevokedMidFetchIsNoPosition() async {
    let log = FetchLog()
    let sut = position(.granted, log: log) { throw CurrentLocation.Failure.denied }
    let result = await sut.read(recent: nil, now: now)
    #expect(result == nil)
    // Access said granted, so the one fetch ran, and it was refused.
    #expect(log.timeouts.count == 1)
    #expect(log.thrown == [String(describing: CurrentLocation.Failure.denied)])
    // The fix goes without a position.
    let request = FixDayClient.request(
      tripID: "t1",
      dayID: "d1",
      reason: .raining,
      stopID: nil,
      position: result,
      baseVersion: 1,
      requestID: "r1"
    )
    #expect(!request.hasLatitude && !request.hasLongitude)
  }
}
