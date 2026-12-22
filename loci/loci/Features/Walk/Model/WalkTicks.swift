import Foundation
import LociConnectProto

/// What a walk on a trip day needs from the day screen: the server's word on
/// each stop, and the tick itself. With it, the walk keeps no progress of its
/// own: it starts at the next open stop and reads every stop's state from the
/// trip, so a tick made in Overview, on the web or from a notification shows
/// in the walk as well.
///
/// A walk without it (a day of an itinerary search, or a trip the traveller
/// may only view) keeps its progress in memory, as it always has.
struct WalkTicks {
  var tripID: String
  var dayID: String
  /// The account walking. A notification's Done is only taken from it.
  var accountID: String
  /// A stop's state, or nil for a stop the trip no longer has.
  var status: (String) -> LiveStopStatus?
  var mark: (String, LiveStopStatus) async -> Void
  /// Stops whose position could not be checked while others in their city
  /// were: arrival there is held to the pin, and offered on screen only.
  var doubtful: Set<String> = []
  /// The trip as the day screen shows it, for the walk's Fix my day chips.
  var trip: (() -> Loci_Trip_TripDraft)?
  /// Where the walk's chips send a fix: the walk's own day, whatever day the screen shows.
  var fixHost: FixDayHost?
  /// The day screen shows a trip the walk was rebuilt from (an edit, a fix or an Undo made
  /// elsewhere), so a stop it adds or puts back is not taken for gone.
  var adopt: ((Loci_Trip_TripDraft) -> Void)?
  /// The trip day a stop is on, for a walk that spans days (`LeftoverWalk`), whose `dayID` is
  /// no day of the trip. Nil for a day walk: every stop is on `dayID`.
  var dayOf: ((String) -> String?)?
  /// The session behind a leftovers walk, so its screen can come back to it.
  var leftovers: LeftoverWalk?
}

extension WalkTicks {
  /// The day screen's ticks. The walk keeps the store until it ends, so a
  /// walk outlives the screen it was started from.
  init(store: LiveDayStore, dayID: String, accountID: String) {
    tripID = store.trip.id
    self.dayID = dayID
    self.accountID = accountID
    status = { store.status(ofStop: $0) }
    mark = { await store.mark(stopID: $0, $1, onDay: dayID) }
    doubtful = DoubtfulPosition.stopIDs(in: store.trip)
    trip = { store.trip }
    fixHost = FixDayHost(store: store, dayID: dayID)
    adopt = { store.adoptEdited($0) }
  }
}
