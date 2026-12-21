import LociConnectProto

/// Who sees what of trip progress. The server switch itself is
/// `EntitlementsStore.tripProgress`; these are the two rules around it.
nonisolated enum TripProgressGate {
  /// A signed-out reader sees the stamp whenever the server sent a finish (P1);
  /// a signed-in one follows the switch.
  static func stampShown(accountID: String?, switchOn: Bool) -> Bool {
    guard let accountID, !accountID.isEmpty else { return true }
    return switchOn
  }

  /// Progress is the owner's: a trip someone else shared has an owner field.
  static func isOwner(_ trip: Loci_Trip_TripDraft) -> Bool {
    !trip.hasOwner
  }
}
