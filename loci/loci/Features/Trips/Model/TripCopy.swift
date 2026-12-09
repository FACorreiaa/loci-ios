import LociConnectProto

/// Which of two copies of a trip to show: a read answered late must not take
/// the page back to a version it has moved past.
nonisolated enum TripCopy {
  typealias Trip = Loci_Trip_TripDraft

  static func newer(_ next: Trip, than shown: Trip?) -> Trip {
    guard let shown, shown.id == next.id, shown.version > next.version else { return next }
    return shown
  }

  /// A load's answer with the newer of its trip and the one shown in it.
  static func newest(_ answer: Loaded<Trip>, shown: Trip?) -> Loaded<Trip> {
    switch answer {
    case .fresh(let trip): .fresh(newer(trip, than: shown))
    case let .stale(trip, since, reason): .stale(newer(trip, than: shown), since: since, reason: reason)
    case .missing: answer
    }
  }
}
