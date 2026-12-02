import Connect
import Foundation
import LociConnectProto
import Observation

/// Whether the server has trip tracking (kept trips, history, notes).
nonisolated enum TripTrackingSupport: Equatable, Sendable {
  /// Not probed yet, or the probe could not tell (offline). Treated as `.old`.
  case unknown
  /// The server answers Unimplemented: today's UI, no new controls.
  case old
  /// The server has the new RPCs.
  case new
}

/// The wire side of the capability probe.
nonisolated enum TripTracking {
  /// `ListTripVersions` for the zero UUID: a server with trip tracking refuses
  /// it with a real code (or answers), an old one answers Unimplemented.
  static func probe() async throws(TripRPCError) {
    var request = Loci_Trip_ListTripVersionsRequest()
    request.tripID = "00000000-0000-0000-0000-000000000000"
    request.pagination.page = 1
    request.pagination.pageSize = 1
    _ = try await TripAPI.call("Could not check trip tracking.", request) {
      await TripAPI.client.listTripVersions(request: $0, headers: [:])
    }
  }
}

/// Detects the server's trip tracking once per launch so the app is safe in any
/// deploy order. New UI shows only for `.new`; `.old` and `.unknown` keep
/// today's UI exactly.
@MainActor @Observable final class TripTrackingStore {
  static let shared = TripTrackingStore(
    probe: TripTracking.probe,
    isSignedIn: { AuthSessionManager.shared.currentUserID != nil }
  )

  private(set) var support: TripTrackingSupport = .unknown

  private let probe: @Sendable () async throws(TripRPCError) -> Void
  private let isSignedIn: () -> Bool

  init(
    probe: @escaping @Sendable () async throws(TripRPCError) -> Void,
    isSignedIn: @escaping () -> Bool
  ) {
    self.probe = probe
    self.isSignedIn = isSignedIn
  }

  /// Probes the server. Does nothing when signed out or once `.new` is known;
  /// `.old` is probed again so a deploy while the app runs is picked up.
  func refresh() async {
    guard isSignedIn(), support != .new else { return }
    do {
      try await probe()
      support = .new
    } catch {
      switch error.code {
      case .unimplemented: support = .old
      // The zero UUID is refused by a server that has the RPC.
      case .notFound, .invalidArgument, .permissionDenied, .failedPrecondition: support = .new
      default: break
      }
    }
  }

  /// A real call answered Unimplemented: the server went back to an old build.
  func noteUnimplemented() { support = .old }

  /// Sign-out: the next account is probed afresh.
  func reset() { support = .unknown }
}
