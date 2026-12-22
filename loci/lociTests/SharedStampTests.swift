import Foundation
import LociConnectProto
import SwiftProtobuf
import Testing

@testable import loci

/// The stamp on a shared trip and the recap's line about the finish.
nonisolated struct SharedStampTests {
  let utc = TimeZone(identifier: "UTC") ?? .gmt
  let now = date(2026, 6, 1)

  static func date(_ year: Int, _ month: Int, _ day: Int) -> Date {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 10)) ?? .distantPast
  }

  func stop(_ id: String, _ status: Loci_Trip_TripStopStatus = .done, at: Date) -> Loci_Trip_TripStop {
    var stop = LiveDayFixtures.stop(id, status: status)
    stop.statusAt = Google_Protobuf_Timestamp(date: at)
    return stop
  }

  func trip(_ stops: [Loci_Trip_TripStop], finished: Date?, visits: Int32) -> Loci_Trip_TripDraft {
    var trip = LiveDayFixtures.trip([LiveDayFixtures.day("d1", stops)])
    if let finished { trip.finishedAt = Google_Protobuf_Timestamp(date: finished) }
    trip.walkVisits = visits
    return trip
  }

  /// Finished 3 Mar with one stop skipped, so there is a tail the page must not draw.
  var finishedTwoVisits: Loci_Trip_TripDraft {
    let mar3 = Self.date(2026, 3, 3)
    return trip([stop("a", at: mar3), stop("b", .skipped, at: mar3)], finished: mar3, visits: 2)
  }

  var allDoneFinished: Loci_Trip_TripDraft {
    let mar3 = Self.date(2026, 3, 3)
    return trip([stop("a", at: mar3), stop("b", at: Self.date(2026, 4, 12))], finished: mar3, visits: 3)
  }

  var notFinished: Loci_Trip_TripDraft {
    trip([stop("a", at: Self.date(2026, 3, 3))], finished: nil, visits: 2)
  }

  func shared(_ trip: Loci_Trip_TripDraft, _ accountID: String?, _ switchOn: Bool) -> String? {
    SharedStamp.text(trip, accountID: accountID, switchOn: switchOn, now: now, timeZone: utc)
  }

  @Test func aSharedTripsStampFollowsP1() {
    #expect(shared(finishedTwoVisits, nil, false) == "Finished 3 Mar · over 2 visits")
    #expect(shared(finishedTwoVisits, "u-1", false) == nil)
    #expect(shared(allDoneFinished, "u-1", true) == "Every stop · 12 Apr · over 3 visits")
    #expect(shared(notFinished, nil, true) == nil)
  }

  @Test func theRecapLine() {
    var card = Loci_Recap_DaysCard()
    card.finishedOn = "2026-03-03"
    card.visits = 2
    #expect(SharedStamp.recapLine(card, accountID: "u-1", switchOn: true, now: now) == "Finished 3 Mar · over 2 visits")
    #expect(SharedStamp.recapLine(card, accountID: "u-1", switchOn: false, now: now) == nil)
    #expect(SharedStamp.recapLine(card, accountID: nil, switchOn: false, now: now) == "Finished 3 Mar · over 2 visits")
    #expect(SharedStamp.recapLine(Loci_Recap_DaysCard(), accountID: nil, switchOn: true, now: now) == nil)
  }

  @Test func theRecapLineSaysEveryStop() {
    var card = Loci_Recap_DaysCard()
    card.finishedOn = "2025-04-12"
    card.visits = 12
    card.everyStop = true
    #expect(SharedStamp.recapLine(card, accountID: nil, switchOn: false, now: now) == "Every stop · 12 Apr 2025 · over 12 visits")
  }
}
