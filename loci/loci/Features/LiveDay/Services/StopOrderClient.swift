import Connect
import Foundation
import LociConnectProto
import Observation

/// SuggestStopOrder, behind a seam for tests.
nonisolated struct StopOrderClient: Sendable {
  var suggest: @Sendable (Loci_Trip_SuggestStopOrderRequest) async throws(TripRPCError) -> Loci_Trip_SuggestStopOrderResponse

  static let live = StopOrderClient { request throws(TripRPCError) in
    try await TripAPI.call("Couldn't find a better order.", request) { await TripAPI.client.suggestStopOrder(request: $0, headers: [:]) }
  }

  /// Answers as a server that predates suggested orders and locks.
  static let unsupported = StopOrderClient { _ throws(TripRPCError) in throw TripRPCError(code: .unimplemented, message: "") }
}

/// Whether the server can lock stops and suggest an order. Its own flag, not
/// trip tracking's: an Unimplemented here must not hide the rest of a trip.
nonisolated enum StopOrderSupport: Equatable, Sendable {
  /// Not asked yet, or the answer could not tell (offline). Treated as no.
  case unknown
  case old
  case new
}

/// Asks the server once per launch whether it has locks and suggested
/// orders. Lock and Best order show only once it says yes.
@MainActor @Observable final class StopOrderCapability {
  static let shared = StopOrderCapability()

  private(set) var support: StopOrderSupport = .unknown
  @ObservationIgnored private var asking: Task<Void, Never>?

  var isSupported: Bool { support == .new }

  /// An empty request: a server with the call refuses it as InvalidArgument
  /// (it wants two points at least), an old one answers Unimplemented. Ask
  /// only signed in: the call wants an account before anything else.
  func refresh(using client: StopOrderClient) async {
    guard support != .new else { return }
    if let asking {
      await asking.value
      return
    }
    let task = Task {
      do throws(TripRPCError) {
        _ = try await client.suggest(Loci_Trip_SuggestStopOrderRequest())
        support = .new
      } catch {
        switch error.code {
        case .unimplemented: support = .old
        case .invalidArgument: support = .new
        default: break
        }
      }
    }
    asking = task
    await task.value
    asking = nil
  }

  /// A real call answered Unimplemented: the server went back to an old build.
  func noteUnimplemented() { support = .old }

  /// For tests and previews.
  func set(_ support: StopOrderSupport) { self.support = support }
}
