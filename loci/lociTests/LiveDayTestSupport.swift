import Connect
import CoreLocation
import Foundation
import LociConnectProto
import Testing

@testable import loci

/// Namespace for the doubles the live day tests share.
nonisolated enum LiveDayTestSupport {
  /// Waits, without a fixed sleep, for something another task is about to do.
  @MainActor static func eventually(_ condition: () async -> Bool) async -> Bool {
    for _ in 0..<4000 {
      if await condition() { return true }
      try? await Task.sleep(for: .milliseconds(1))
    }
    return false
  }
}

/// A door the test holds shut: callers wait at it until the test lets them by.
actor Gate {
  private var isHolding = false
  private var waiting: [CheckedContinuation<Void, Never>] = []
  private var watchers: [(count: Int, continuation: CheckedContinuation<Void, Never>)] = []
  private(set) var arrivals = 0

  func hold() { isHolding = true }

  /// Lets everyone waiting through, and everyone after them.
  func open() {
    isHolding = false
    releaseWaiting()
  }

  /// Lets through those waiting now; later callers wait again.
  func releaseWaiting() {
    let held = waiting
    waiting = []
    held.forEach { $0.resume() }
  }

  func pass() async {
    arrivals += 1
    let ready = watchers.filter { $0.count <= arrivals }
    watchers.removeAll { $0.count <= arrivals }
    ready.forEach { $0.continuation.resume() }
    guard isHolding else { return }
    await withCheckedContinuation { waiting.append($0) }
  }

  /// Returns once `count` callers in all have reached the door.
  func arrived(_ count: Int) async {
    guard arrivals < count else { return }
    await withCheckedContinuation { watchers.append((count, $0)) }
  }
}

/// The 600 ms wait, in the test's hands: nothing is due until `fire()`.
actor ManualDelay {
  private var waiting: [CheckedContinuation<Void, Never>] = []
  private(set) var asked: [Duration] = []

  func sleep(_ duration: Duration) async {
    asked.append(duration)
    await withCheckedContinuation { waiting.append($0) }
  }

  /// Ends every wait begun so far, once `count` waits in all have begun: a
  /// wait starts on its own task, a moment after the drop that asked for it.
  func fire(afterAsks count: Int) async {
    var tries = 0
    while asked.count < count {
      tries += 1
      guard tries < 4000 else {
        Issue.record("Only \(asked.count) of \(count) waits were begun")
        break
      }
      try? await Task.sleep(for: .milliseconds(1))
    }
    let held = waiting
    waiting = []
    held.forEach { $0.resume() }
  }

  nonisolated var closure: @Sendable (Duration) async -> Void {
    { await self.sleep($0) }
  }
}

/// A TripService that keeps a trip, checks versions like the real one, and
/// fails when told to.
actor FakeTripServer {
  typealias Trip = Loci_Trip_TripDraft

  private(set) var trip: Trip
  private(set) var log: [String] = []
  /// Errors for the coming saves, in order; nil lets one through.
  private var failures: [TripRPCError?] = []
  private var getFailures: [TripRPCError?] = []
  /// Every save waits here while it is held.
  let saves = Gate()

  init(_ trip: Trip) { self.trip = trip }

  func failNextSaves(_ errors: [TripRPCError?]) { failures = errors }
  func failNextGets(_ errors: [TripRPCError?]) { getFailures = errors }

  /// A change made somewhere else: the version moves on.
  func editElsewhere(_ change: @Sendable (inout Trip) -> Void) {
    change(&trip)
    trip.version += 1
  }

  /// A change that moves no version, as a tick is.
  func change(_ change: @Sendable (inout Trip) -> Void) { change(&trip) }

  var saveCalls: [String] { log.filter { !$0.hasPrefix("get") } }

  nonisolated var client: TripEditClient {
    TripEditClient(
      trip: { _ throws(TripRPCError) in try await self.get() },
      tripForSession: { _ throws(TripRPCError) in nil },
      reorder: { _, day, ids, version throws(TripRPCError) in
        try await self.save("reorder:\(day):\(ids.joined(separator: ",")):v\(version)", version: version) { trip in
          TripOrder.applying(order: ids, dayID: day, to: trip)
        }
      },
      move: { _, stop, day, index, version throws(TripRPCError) in
        try await self.save("move:\(stop)->\(day)@\(index):v\(version)", version: version) { trip in
          TripOrder.applyingMove(stopID: stop, toDayID: day, toIndex: index, to: trip)
        }
      },
      remove: { _, stop, version throws(TripRPCError) in
        try await self.save("remove:\(stop):v\(version)", version: version) { trip in TripOrder.removing(stop, from: trip) }
      },
      add: { _, day, stop, after, version throws(TripRPCError) in
        // The server names the stop: here, after what it is called.
        try await self.save("add:\(stop.name)(\(stop.id))->\(day)@\(after ?? "end"):v\(version)", version: version) { trip in
          var named = stop
          named.id = stop.name.lowercased()
          return TripOrder.adding(named, dayID: day, afterStopID: after, to: trip)
        }
      },
      lock: { _, stop, locked, version throws(TripRPCError) in
        try await self.save("lock:\(stop):\(locked):v\(version)", version: version) { trip in
          TripOrder.settingLocked(locked, stopID: stop, in: trip)
        }
      }
    )
  }

  private func get() throws(TripRPCError) -> Trip {
    log.append("get")
    if !getFailures.isEmpty, let error = getFailures.removeFirst() { throw error }
    return trip
  }

  private func save(_ entry: String, version: Int64, _ change: @Sendable (Trip) -> Trip) async throws(TripRPCError) -> Trip {
    log.append(entry)
    await saves.pass()
    if !failures.isEmpty, let error = failures.removeFirst() { throw error }
    guard version == trip.version else { throw TripRPCError(code: .failedPrecondition, message: "version conflict") }
    trip = change(trip)
    trip.version += 1
    // Like the real edit RPCs: the trip comes back without the viewer's role.
    var answer = trip
    answer.viewerRole = .unspecified
    return answer
  }
}

/// Directions that count their calls and answer from a script.
actor FakeDirections {
  private(set) var calls: [LegKey] = []
  private var failures: [DirectionsError] = []
  private var alwaysFail: DirectionsError?
  private var missingMode: TravelMode?
  let gate = Gate()

  func failNext(_ errors: [DirectionsError]) { failures = errors }
  func failAlways(_ error: DirectionsError?) { alwaysFail = error }
  /// A mode with no routes at all, as cycling is in most of the world.
  func failMode(_ mode: TravelMode?) { missingMode = mode }

  func count(_ mode: TravelMode) -> Int { calls.filter { $0.mode == mode }.count }

  nonisolated var closure: RouteLegCache.Directions {
    { from, to, mode throws(DirectionsError) in try await self.answer(from, to, mode) }
  }

  /// A real answer is recognisable: 1,000 m and 600 s, whatever the leg.
  static let real = RouteLeg(coordinates: [], meters: 1000, seconds: 600)

  private func answer(_ from: CLLocationCoordinate2D, _ to: CLLocationCoordinate2D, _ mode: TravelMode) async throws(DirectionsError) -> RouteLeg {
    calls.append(LegKey(from: from, to: to, mode: mode))
    await gate.pass()
    if let alwaysFail { throw alwaysFail }
    if mode == missingMode { throw .failed }
    if !failures.isEmpty { throw failures.removeFirst() }
    return RouteLeg(coordinates: [from, to], meters: Self.real.meters, seconds: Self.real.seconds)
  }
}

/// A clock the cache's pacing runs on: sleeping moves it forward at once.
nonisolated final class FakeClock: @unchecked Sendable {
  private let lock = NSLock()
  private var time = Date(timeIntervalSince1970: 1_800_000_000)
  private var naps: [TimeInterval] = []

  var slept: [TimeInterval] { lock.withLock { naps } }

  func now() -> Date { lock.withLock { time } }

  func sleep(_ seconds: TimeInterval) {
    lock.withLock {
      naps.append(seconds)
      time = time.addingTimeInterval(seconds)
    }
  }

  func advance(_ seconds: TimeInterval) { lock.withLock { time = time.addingTimeInterval(seconds) } }
}

/// MarkStop that records what it was sent and fails when told to.
actor FakeMarks {
  private(set) var sent: [StopMark] = []
  private var recordsVisits = false
  private var failures: [TripRPCError?] = []
  private var alwaysFail: TripRPCError?
  let gate = Gate()

  func failNext(_ errors: [TripRPCError?]) { failures = errors }
  func failAlways(_ error: TripRPCError?) { alwaysFail = error }
  /// A server that files a stop's visit with its tick; by default it is one from before that.
  func recordVisits() { recordsVisits = true }

  nonisolated var client: StopMarkClient {
    StopMarkClient { mark throws(TripRPCError) in try await self.mark(mark) }
  }

  private func mark(_ mark: StopMark) async throws(TripRPCError) -> Loci_Gamification_MarkStopResponse {
    await gate.pass()
    if let alwaysFail { throw alwaysFail }
    if !failures.isEmpty, let error = failures.removeFirst() { throw error }
    sent.append(mark)
    var response = Loci_Gamification_MarkStopResponse()
    response.status = mark.status.proto
    response.pointsAwarded = mark.status == .done ? 10 : 0
    response.visitRecorded = recordsVisits && mark.status == .done
    return response
  }
}
