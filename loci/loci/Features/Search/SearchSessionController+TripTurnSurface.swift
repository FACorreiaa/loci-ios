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

  /// Where a search-quota refusal shows. On a results page with no card yet, `keepsPage` puts nothing
  /// back over it, so today's failed state reaches the page's rail and its "See Pro plans": false.
  /// On a panel or under a card nothing draws a failed search state: the turn's limit notice, true.
  /// After a search event it is that search's failure, on its own results page: false.
  nonisolated static func limitIsTheTurns(_ envelope: SearchEnvelope, turn: TripTurn?) -> Bool {
    guard let turn, turn.onlyTripEvents else { return false }
    return !(keepsPage(envelope) && !turn.hasCards)
  }

  /// The turn Stop leaves. A trip turn with nothing applied gets "Stopped." and Try again, which
  /// re-sends the same request id. A held pick stays held: the server may already have applied it
  /// (ruling 6), and the replay then brings back its card and Undo. A Search instead is a search:
  /// Try again could charge it twice. Anything else is left as it is.
  nonisolated static func stoppedTurn(_ turn: TripTurn?, envelope: SearchEnvelope?) -> TripTurn? {
    guard var turn, let envelope, envelope.intent != "search", waitsForForeground(envelope), turn.edit?.state != .applied
    else { return turn }
    turn.notice = .failed(TripEditCopy.stopped)
    return turn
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
