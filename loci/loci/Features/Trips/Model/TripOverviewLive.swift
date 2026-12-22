import Foundation
import LociConnectProto

/// What Overview takes from the Day beside it: the ticks as shown, the Walk's ticks, and Pick up.
///
/// Everything drawn from ticks reads `trip` and `status`, never Overview's own
/// copy, and is read again through `reload`: Overview's own reload would hand
/// its trip to a running walk and wind a later tick back.
struct TripOverviewLive {
  /// The store's trip: ticks, `fromHistory` and the finish as last read.
  var trip: () -> Loci_Trip_TripDraft
  /// Reads the trip again with unsent ticks on top, and notes that the lists are stale.
  var reload: () async -> Void
  var status: (String) -> LiveStopStatus?
  /// The ticks for a walk on a day of this trip. Nil when the traveller may not tick.
  var ticks: (WalkDay) -> WalkTicks?
  var markAnywhere: (String, LiveStopStatus) async -> Void
  var progressOn: () -> Bool
  var progress: TripProgressModel
  /// Starts the walk over what is left, or goes back to it. Nil when there is none.
  var onPickUp: (() -> Void)?
  /// The walk over what is left is running: the way back to it, and to its End, stays.
  var isPickedUp: () -> Bool = { false }
  /// Writes what "Mark them seen" marked into the store, ahead of the read.
  var noteSeen: ([String]) -> Void = { _ in }

  /// The line under a stop's name on Overview, read from the store's copy of the
  /// stop. Nil with the switch off. Only the owner is told where they have been.
  func note(for stop: Loci_Trip_TripStop, isOwner: Bool) -> String? {
    guard progressOn() else { return nil }
    let current = trip().days.lazy.flatMap(\.stops).first { $0.id == stop.id } ?? stop
    return TripProgressText.stopNote(
      current,
      shown: status(stop.id) ?? LiveStopStatus(current.status),
      seenAt: isOwner ? progress.seenBefore[stop.id] : nil,
      isOwner: isOwner,
      timeZone: .current
    )
  }
}
