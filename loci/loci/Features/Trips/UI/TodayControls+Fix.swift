import LociConnectProto
import SwiftUI

extension TodayControls {
  /// The one "today" decision, from the gate and nothing else.
  static func fixRole(trip: Loci_Trip_TripDraft, day: Loci_Trip_TripDay, switchOn: Bool, now: Date = Date()) -> FixDayRole? {
    FixDayGate.role(trip: trip, day: day, switchOn: switchOn, now: now)
  }

  static func fixHost(
    trip: Loci_Trip_TripDraft,
    day: Loci_Trip_TripDay,
    isOffline: Bool,
    onFixed: ((Loci_Trip_TripDraft) async -> Void)?,
    current: (() -> Loci_Trip_TripDraft)? = nil,
    beforeFlush: @escaping () async -> Void = {},
    outbox: StopMarkOutbox = StopMarkOutbox(),
    marks: StopMarkClient = .live,
    accountID: @escaping () -> String = { AuthSessionManager.shared.currentUserID ?? "" }
  ) -> FixDayHost {
    .outside(
      trip: current ?? { trip },
      dayID: day.id,
      isOffline: { isOffline },
      adopt: { await onFixed?($0) },
      outbox: outbox,
      marks: marks,
      accountID: accountID,
      beforeFlush: beforeFlush
    )
  }
}

/// The editor's day header, under its title row: Start / Next / Done and the
/// Fix my day chips, on the trip's today only.
struct TripDayHeaderToday: View {
  let trip: Loci_Trip_TripDraft
  let day: Loci_Trip_TripDay
  let isOffline: Bool
  let onFixed: (Loci_Trip_TripDraft) async -> Void
  var current: (() -> Loci_Trip_TripDraft)?
  var beforeFlush: () async -> Void = {}

  var body: some View {
    if DayTimeline.today(in: trip)?.id == day.id {
      TodayControls(trip: trip, day: day, isOffline: isOffline, onFixed: onFixed, current: current, beforeFlush: beforeFlush)
        .textCase(nil)
    }
  }
}
