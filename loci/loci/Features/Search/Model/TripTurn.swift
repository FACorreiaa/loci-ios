// swiftlint:disable:this file_name
import Foundation

/// Where a chat request was typed, so a trip edit it proposes is drawn there and nowhere else.
/// Set on a request means "this surface can draw trip edits".
nonisolated enum TripTurnSurface: Equatable, Sendable, Codable {
  case discover, assistant, results(sessionId: String), planner(tripId: String)
}
