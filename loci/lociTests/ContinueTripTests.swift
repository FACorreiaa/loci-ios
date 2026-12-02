import Foundation
import LociConnectProto
import SwiftProtobuf
import Testing

@testable import loci

struct ContinueTripTests {
  private var utc: Calendar {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "UTC") ?? .current
    return c
  }

  private func at(_ d: Int, _ h: Int = 12) throws -> Date {
    try #require(utc.date(from: DateComponents(year: 2026, month: 10, day: d, hour: h)))
  }

  /// `saved` is the day of October the trip was kept; nil makes a draft.
  private func trip(_ id: String, days: [Int], saved: Int? = nil, member: Bool = false) throws -> Loci_Trip_TripDraft {
    var t = Loci_Trip_TripDraft()
    t.id = id
    t.cityName = "Lisbon"
    for (i, d) in days.enumerated() {
      var day = Loci_Trip_TripDay()
      day.id = "\(id)-\(i)"
      day.dayNumber = Int32(i + 1)
      day.date = Google_Protobuf_Timestamp(date: try at(d, 0))
      t.days.append(day)
    }
    if let saved { t.savedAt = Google_Protobuf_Timestamp(date: try at(saved)) }
    if member { t.owner = Loci_Social_PublicUser() }
    return t
  }

  @Test func upcomingBeatsLatestKept() throws {
    let past = try trip("past", days: [1, 2], saved: 5)
    let soon = try trip("soon", days: [25, 26], saved: 2)
    let later = try trip("later", days: [28], saved: 3)
    let pick = try #require(ContinueTrip.pick(trips: [past, later, soon], now: try at(20), calendar: utc))
    #expect(pick.kind == .upcoming)
    #expect(pick.trip.id == "soon")
  }

  @Test func latestKeptIsNewestSavedAtNotUpdatedAt() throws {
    var older = try trip("older", days: [1], saved: 3)
    older.updatedAt = Google_Protobuf_Timestamp(date: try at(18))
    let newer = try trip("newer", days: [2], saved: 9)
    let pick = try #require(ContinueTrip.pick(trips: [older, newer], now: try at(20), calendar: utc))
    #expect(pick.kind == .latestKept)
    #expect(pick.trip.id == "newer")
  }

  @Test func nilWhenOnlyDrafts() throws {
    let draft = try trip("d", days: [25])
    #expect(ContinueTrip.pick(trips: [draft], now: try at(20), calendar: utc) == nil)
  }

  @Test func nilOnOldServerData() throws {
    // An old server never sets savedAt, so nothing counts as kept.
    let a = try trip("a", days: [1])
    let b = try trip("b", days: [25])
    #expect(ContinueTrip.pick(trips: [a, b], now: try at(20), calendar: utc) == nil)
  }

  @Test func memberTripsAreIgnored() throws {
    let shared = try trip("shared", days: [25], saved: 9, member: true)
    #expect(ContinueTrip.pick(trips: [shared], now: try at(20), calendar: utc) == nil)
    let own = try trip("own", days: [1], saved: 2)
    #expect(ContinueTrip.pick(trips: [shared, own], now: try at(20), calendar: utc)?.trip.id == "own")
  }
}
