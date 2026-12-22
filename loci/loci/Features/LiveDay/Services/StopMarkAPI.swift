import Connect
import CoreLocation
import Foundation
import LociConnectProto
import SwiftProtobuf

/// One tick: a stop of a trip day set to open, done or skipped.
nonisolated struct StopMark: Codable, Equatable, Sendable {
  /// Whose tick it is: the account signed in when it was made.
  var accountID: String
  var tripID: String
  var dayID: String
  var stopID: String
  var status: LiveStopStatus
  /// When the traveller tapped, which is not when it reaches the server.
  var markedAt: Date
  /// Where the phone was at that moment, when it knew. Kept with the tick and
  /// sent as it was, however late: it says when the traveller was there.
  var fix: Fix?
  /// The visit the stop stands for, for a server that does not file it.
  var visit: SpotVisit?

  nonisolated struct Fix: Codable, Equatable, Sendable {
    var latitude: Double
    var longitude: Double
    var accuracy: Double
    var observedAt: Date

    /// Nil for a reading that says nothing: CoreLocation marks one with a
    /// negative accuracy, and the server turns away one worse than 10 km,
    /// along with the tick it came with.
    init?(_ location: CLLocation) {
      guard (0...10_000).contains(location.horizontalAccuracy), CLLocationCoordinate2DIsValid(location.coordinate) else { return nil }
      latitude = location.coordinate.latitude
      longitude = location.coordinate.longitude
      accuracy = location.horizontalAccuracy
      observedAt = location.timestamp
    }

    var location: CLLocation {
      CLLocation(
        coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: longitude),
        altitude: 0,
        horizontalAccuracy: accuracy,
        verticalAccuracy: -1,
        timestamp: observedAt
      )
    }

    var proto: Loci_Travelhistory_DeviceFix {
      var fix = Loci_Travelhistory_DeviceFix()
      fix.latitude = latitude
      fix.longitude = longitude
      fix.accuracyM = accuracy
      fix.observedAt = .init(date: observedAt)
      return fix
    }
  }
}

/// What became of a tick that did not reach the server.
nonisolated enum StopMarkFailure: Equatable, Sendable {
  /// The phone could not reach the server: keep the tick and send it later.
  case offline
  /// The server answered no: take the tick back and say so.
  case refused

  /// Connect reports no network, a lost connection or a timeout as
  /// Unavailable or DeadlineExceeded, and a URLSession failure it has no name
  /// for as Unknown (`Code.fromURLSessionCode`). A call the view cancelled
  /// never reached a verdict either. Anything else is the server's answer.
  init(_ error: TripRPCError) {
    switch error.code {
    case .unavailable, .deadlineExceeded, .unknown, .canceled, nil: self = .offline
    default: self = .refused
    }
  }
}

/// MarkStop, as a value of closures so tests hand in their own.
nonisolated struct StopMarkClient: Sendable {
  var mark: @Sendable (_ mark: StopMark) async throws(TripRPCError) -> Loci_Gamification_MarkStopResponse

  static let live = StopMarkClient { mark throws(TripRPCError) in try await StopMarkAPI.mark(mark) }
}

/// GamificationService.MarkStop: the tick on a stop of the caller's own trip.
nonisolated enum StopMarkAPI {
  private static let client = Loci_Gamification_GamificationServiceClient(client: ConnectTransport.shared.protocolClient)

  static func mark(_ mark: StopMark) async throws(TripRPCError) -> Loci_Gamification_MarkStopResponse {
    try await TripAPI.call(String(localized: "Could not update the stop."), request(for: mark)) {
      await client.markStop(request: $0, headers: [:])
    }
  }

  static func request(for mark: StopMark, timezone: String = TimeZone.current.identifier) -> Loci_Gamification_MarkStopRequest {
    var request = Loci_Gamification_MarkStopRequest()
    request.tripID = mark.tripID
    request.dayID = mark.dayID
    request.stopID = mark.stopID
    request.status = mark.status.proto
    request.timezone = timezone
    // When the traveller tapped, however late it is sent: a kept tick says when they were there.
    request.markedAt = .init(date: mark.markedAt)
    // Only a stop marked done is a visit. An older server ignores the field.
    if mark.status == .done, let fix = mark.fix { request.deviceLocation = fix.proto }
    return request
  }
}

/// Ticks the server has not answered for, kept on the phone from the moment
/// they are set, so neither being offline nor a killed app loses one. One per
/// account and stop: the last state wins, whichever screen set it. A tick is
/// read and sent only for the account that made it.
nonisolated struct StopMarkOutbox: @unchecked Sendable {
  static let key = "loci_stop_mark_outbox"
  /// A tick nobody could send for this long is given up on.
  static let keep: TimeInterval = 7 * 24 * 3600

  var defaults: UserDefaults = .standard

  func all(now: Date = Date()) -> [StopMark] {
    let stored = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([StopMark].self, from: $0) } ?? []
    let fresh = stored.filter { now.timeIntervalSince($0.markedAt) < Self.keep }
    if fresh.count != stored.count { save(fresh) }
    return fresh
  }

  func marks(accountID: String, tripID: String, now: Date = Date()) -> [StopMark] {
    all(now: now).filter { $0.accountID == accountID && $0.tripID == tripID }
  }

  /// Keeps the tick, in place of any older one for the same stop.
  func put(_ mark: StopMark) {
    save(all().filter { !Self.sameStop($0, mark) } + [mark])
  }

  /// Forgets the tick, unless a newer one for the stop has taken its place.
  func remove(_ mark: StopMark) {
    save(all().filter { $0 != mark })
  }

  /// A tick the server took, with what it said: points, a finished day, badges.
  nonisolated struct Sent: Equatable, Sendable {
    var mark: StopMark
    var response: Loci_Gamification_MarkStopResponse
  }

  nonisolated struct Flush: Equatable, Sendable {
    var sent: [Sent] = []
    /// Ticks the server would not take. They are forgotten; the caller takes
    /// them back on screen.
    var refused: [StopMark] = []
    /// The phone is still offline: what is left stays for the next try.
    var isOffline = false
  }

  /// Sends what the account has kept for the trip, oldest first. Stops at the
  /// first sign of being offline, and when `isCurrent` says the account has
  /// changed. A tick is forgotten once answered for, unless a newer one for
  /// the same stop came in meanwhile.
  func flush(
    accountID: String,
    tripID: String,
    using client: StopMarkClient,
    while isCurrent: () -> Bool = { true }
  ) async -> Flush {
    var result = Flush()
    for mark in marks(accountID: accountID, tripID: tripID).sorted(by: { $0.markedAt < $1.markedAt }) {
      guard isCurrent() else { return result }
      // Replaced by a newer choice while the one before it was being sent.
      guard all().contains(mark) else { continue }
      do {
        let response = try await client.mark(mark)
        remove(mark)
        result.sent.append(Sent(mark: mark, response: response))
      } catch {
        if StopMarkFailure(error) == .offline {
          result.isOffline = true
          return result
        }
        remove(mark)
        result.refused.append(mark)
      }
    }
    return result
  }

  private func save(_ marks: [StopMark]) {
    if let data = try? JSONEncoder().encode(marks) { defaults.set(data, forKey: Self.key) }
  }

  private static func sameStop(_ a: StopMark, _ b: StopMark) -> Bool {
    a.accountID == b.accountID && a.tripID == b.tripID && a.stopID == b.stopID
  }
}
