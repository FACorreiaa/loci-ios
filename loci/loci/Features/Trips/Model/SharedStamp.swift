import Foundation
import LociConnectProto
import SwiftProtobuf

/// The finish, on pages a visitor can read: a shared trip, an invite and the recap. The
/// stamp's words only, under `TripProgressGate.stampShown`.
nonisolated enum SharedStamp {
  static func text(
    _ trip: Loci_Trip_TripDraft, accountID: String?, switchOn: Bool, now: Date, timeZone: TimeZone
  ) -> String? {
    guard TripProgressGate.stampShown(accountID: accountID, switchOn: switchOn) else { return nil }
    return TripProgressText.stamp(trip, TripProgress(trip), now: now, timeZone: timeZone)?.text
  }

  /// The invite carries the facts, not the trip, so there is no last-tick date to show.
  static func text(
    _ invite: Loci_Trip_TripInvitePreview, accountID: String?, switchOn: Bool, now: Date, timeZone: TimeZone
  ) -> String? {
    guard TripProgressGate.stampShown(accountID: accountID, switchOn: switchOn) else { return nil }
    return TripProgressText.stampText(
      finishedAt: invite.hasFinishedAt ? invite.finishedAt.date : nil,
      everyStop: invite.everyStop,
      everyStopAt: nil,
      visits: Int(invite.walkVisits),
      now: now,
      timeZone: timeZone
    )
  }

  static func recapLine(_ card: Loci_Recap_DaysCard, accountID: String?, switchOn: Bool, now: Date) -> String? {
    guard TripProgressGate.stampShown(accountID: accountID, switchOn: switchOn) else { return nil }
    return TripProgressText.finishOnLine(
      finishedOn: card.finishedOn,
      visits: Int(card.visits),
      everyStop: card.everyStop,
      now: now
    )
  }
}
