import Foundation
import LociConnectProto
import SwiftProtobuf

/// The stamp, as the trip card and header draw it (drawn upper case, mono).
nonisolated struct TripStamp: Equatable, Sendable {
  var text: String
  var tail: String?
}

/// The words of trip progress, built from `TripProgress` and plain facts.
/// Dates are en_GB in the zone given, so a test never meets the machine's.
nonisolated enum TripProgressText {
  private static func formatter(template: String, timeZone: TimeZone) -> DateFormatter {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_GB")
    formatter.timeZone = timeZone
    formatter.setLocalizedDateFormatFromTemplate(template)
    return formatter
  }

  private static func year(_ date: Date, _ timeZone: TimeZone) -> Int {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    return calendar.component(.year, from: date)
  }

  /// "3 Mar", or "3 Mar 2025" when the year is not `now`'s, both read in `timeZone`.
  static func stampDate(_ date: Date, now: Date, timeZone: TimeZone) -> String {
    let template = year(date, timeZone) == year(now, timeZone) ? "d MMM" : "d MMM y"
    return formatter(template: template, timeZone: timeZone).string(from: date)
  }

  static func cardLine(_ trip: Loci_Trip_TripDraft, now: Date, timeZone: TimeZone) -> String? {
    let p = TripProgress(trip)
    if trip.hasFinishedAt {
      return p.everyStop
        ? TripProgressCopy.everyStopHead
        : TripProgressCopy.finished(stampDate(trip.finishedAt.date, now: now, timeZone: timeZone))
    }
    return p.seen == 0 ? nil : TripProgressCopy.seenOf(p.seen, p.total)
  }

  static func progressLine(_ p: TripProgress, now: Date, timeZone: TimeZone) -> String? {
    guard p.seen > 0 else { return nil }
    let count = TripProgressCopy.seenOf(p.seen, p.total)
    guard let last = p.lastWalkedAt else { return count }
    return "\(count) · \(TripProgressCopy.lastWalked(stampDate(last, now: now, timeZone: timeZone)))"
  }

  /// The stamp's words from the facts alone, for a page that holds no trip.
  static func stampText(
    finishedAt: Date?, everyStop: Bool, everyStopAt: Date?, visits: Int, now: Date, timeZone: TimeZone
  ) -> String? {
    guard let finishedAt else { return nil }
    let head =
      everyStop
      ? "\(TripProgressCopy.everyStopHead) · \(stampDate(everyStopAt ?? finishedAt, now: now, timeZone: timeZone))"
      : TripProgressCopy.finished(stampDate(finishedAt, now: now, timeZone: timeZone))
    return visits >= 2 ? "\(head) · \(TripProgressCopy.overVisits(visits))" : head
  }

  static func stamp(_ trip: Loci_Trip_TripDraft, _ p: TripProgress, now: Date, timeZone: TimeZone) -> TripStamp? {
    let finishedAt = trip.hasFinishedAt ? trip.finishedAt.date : nil
    let visits = Int(trip.walkVisits)
    guard
      let text = stampText(
        finishedAt: finishedAt,
        everyStop: p.everyStop,
        everyStopAt: p.everyStopAt,
        visits: visits,
        now: now,
        timeZone: timeZone
      )
    else { return nil }
    if p.open > 0 { return TripStamp(text: text, tail: TripProgressCopy.newStops(p.open)) }
    if p.skipped > 0 { return TripStamp(text: text, tail: TripProgressCopy.left(p.skipped)) }
    return TripStamp(text: text, tail: nil)
  }

  /// "Been here · Mar 2026", or "Been here" with no date.
  static func beenHere(_ visitedAt: Date?, timeZone: TimeZone) -> String {
    guard let visitedAt else { return TripProgressCopy.beenHere }
    return "\(TripProgressCopy.beenHere) · \(formatter(template: "MMM y", timeZone: timeZone).string(from: visitedAt))"
  }

  /// "Earned here: Unfinished Business · Trailhead Silver": a track's tier follows its title with a space.
  static func earnedLine(_ earned: [Loci_Achievement_AchievementSummary]) -> String? {
    guard !earned.isEmpty else { return nil }
    let names = earned.map { item in
      item.kindValue == .track && item.tierValue != .unranked ? "\(item.title) \(item.tierValue.name)" : item.title
    }
    return TripProgressCopy.earnedHere(names.joined(separator: " · "))
  }

  /// The recap's line. `finishedOn` is a plain YYYY-MM-DD, read by its parts at noon UTC so no zone moves it.
  static func finishOnLine(finishedOn: String, visits: Int, everyStop: Bool, now: Date) -> String? {
    let parts = finishedOn.split(separator: "-", omittingEmptySubsequences: false)
    guard parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
      let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2])
    else { return nil }
    let utc = TimeZone(identifier: "UTC") ?? .gmt
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = utc
    guard let noon = calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12))
    else { return nil }
    return stampText(
      finishedAt: noon,
      everyStop: everyStop,
      everyStopAt: nil,
      visits: visits,
      now: now,
      timeZone: utc
    )
  }

  /// The note under a stop's name. `seenAt` is nil for no match, `.some(nil)` for a match with no date.
  static func stopNote(
    _ stop: Loci_Trip_TripStop, shown: LiveStopStatus, seenAt: Date??, isOwner: Bool, timeZone: TimeZone
  ) -> String? {
    let been: String? = isOwner ? seenAt.map { beenHere($0, timeZone: timeZone) } : nil
    switch shown {
    case .done:
      return isOwner && stop.fromHistory ? TripProgressCopy.seenBefore : TripProgressCopy.walked
    case .skipped:
      return been.map { "\(TripProgressCopy.skipped) · \($0)" } ?? TripProgressCopy.skipped
    case .open:
      return been
    }
  }
}

/// Every string of trip progress, held once.
nonisolated enum TripProgressCopy {
  static let pickUp = "Pick up where you left off"
  static let pickUpShort = "Pick up"
  static let nothingLeft = "Nothing left to see"
  static let ordering = "Ordering your stops…"
  static let skippedLastTime = "skipped last time"
  static let notNow = "Not now"
  static let seenBefore = "Seen before"
  static let walked = "Walked"
  static let skipped = "Skipped"
  static let beenHere = "Been here"
  static let undo = "Undo"
  static let markSeenFailed = "We couldn't mark those places. Nothing was changed."
  static let finishAsk = "This will finish your trip"
  static let finishAskDetail = "It gets the Finished stamp. Undo reopens the places, but the stamp stays."
  static let markAndFinish = "Mark and finish"
  static let everyStopHead = "Every stop"
  static let tripFinished = "Trip finished"
  static let stopDone = "Stop done"

  static func left(_ n: Int) -> String { "\(n) left" }
  static func newStops(_ n: Int) -> String { n == 1 ? "1 new stop" : "\(n) new stops" }
  static func leftIn(_ n: Int, _ city: String) -> String { "\(n) left in \(city)" }
  static func leftToSee(_ city: String) -> String { "Left to see · \(city)" }
  static func allSeen(_ city: String) -> String { "All seen in \(city)" }
  static func doneForNow(_ city: String) -> String { "Done for now in \(city)" }
  static func alreadySeen(_ n: Int) -> String { "You've already seen \(n) of these places." }
  static func markSeenButton(_ n: Int) -> String { n == 1 ? "Mark it seen" : "Mark them seen" }
  static func markSeenSpoken(_ n: Int) -> String {
    n == 1 ? "Mark the place you've already seen" : "Mark \(n) places you've already seen"
  }
  static func markedSeen(_ n: Int) -> String { "\(n) marked seen" }
  static func everyStop(_ title: String) -> String { "\(everyStopHead) · \(title)" }
  static func dayFinished(_ n: Int) -> String { "Day \(n) finished" }

  static func seenOf(_ seen: Int, _ total: Int) -> String { "\(seen) of \(total) seen" }
  static func lastWalked(_ date: String) -> String { "last walked \(date)" }
  static func finished(_ date: String) -> String { "Finished \(date)" }
  static func overVisits(_ n: Int) -> String { "over \(n) visits" }
  static func earnedHere(_ names: String) -> String { "Earned here: \(names)" }
}
