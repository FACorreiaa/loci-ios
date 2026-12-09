import Foundation

// MARK: - Trip turn surface

/// What a results page keeps while a trip turn typed on it stops or fails. Pure, so the
/// main file only calls them and its stored state stays private.
extension SearchSessionController {
  /// A trip turn typed on a results page that is still a trip turn: no search event has come, and it is
  /// not a Search instead waiting on its search. Its page stays; a failed state there would offer
  /// "Run the search again", a charged search without the capability (Task 6 review ⚠️c, Task 7 Minor 4).
  nonisolated static func keepsPage(_ envelope: SearchEnvelope?) -> Bool {
    guard let envelope, case .results = envelope.surface else { return false }
    return waitsForForeground(envelope)
  }

  /// What Stop leaves. A turn that keeps its page puts back the page it was typed on, or none, so a
  /// page restored from disk falls back to its own copy. Anything else is today's stop.
  nonisolated static func stopped(_ state: SearchState, prior: SearchState?, keepsPage: Bool) -> SearchState {
    if keepsPage { return prior ?? SearchState() }
    var stopped = state
    stopped.status = state.hasResult ? .completed : .failed(SearchState.stoppedMessage)
    return stopped
  }
}
