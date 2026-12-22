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

  // MARK: Pick up

  private func march(_ d: Int) throws -> Google_Protobuf_Timestamp {
    Google_Protobuf_Timestamp(date: try #require(utc.date(from: DateComponents(year: 2026, month: 3, day: d, hour: 12))))
  }

  /// A kept, past trip: `seen` stops ticked on `walkedOn` March, then `open` and `skipped` ones.
  private func walked(
    _ id: String, walkedOn: Int, seen: Int = 2, open: Int = 5, skipped: Int = 0, saved: Int = 2, days: [Int] = [1]
  ) throws -> Loci_Trip_TripDraft {
    var t = try trip(id, days: days, saved: saved)
    let marks: [Loci_Trip_TripStopStatus] =
      Array(repeating: .done, count: seen) + Array(repeating: .unspecified, count: open) + Array(repeating: .skipped, count: skipped)
    let at = try march(walkedOn)
    t.days[0].stops = marks.enumerated().map { index, mark in
      var stop = Loci_Trip_TripStop()
      stop.id = "\(id)-s\(index)"
      stop.status = mark
      if mark != .unspecified { stop.statusAt = at }
      return stop
    }
    return t
  }

  private func pickUp(_ trips: [Loci_Trip_TripDraft], progress: Bool = true) throws -> ContinueTrip? {
    ContinueTrip.pick(trips: trips, now: try at(20), calendar: utc, progress: progress)
  }

  @Test func anUpcomingTripStillWins() throws {
    let unfinished = try walked("walked", walkedOn: 9)
    let soon = try trip("soon", days: [25], saved: 1)
    let pick = try #require(try pickUp([unfinished, soon]))
    #expect(pick.kind == .upcoming)
    #expect(pick.trip.id == "soon")
  }

  @Test func theMostRecentlyWalkedUnfinishedTripTakesTheBand() throws {
    let older = try walked("walked-mar3", walkedOn: 3, saved: 4)
    let newer = try walked("walked-mar9", walkedOn: 9, open: 3, skipped: 2)
    let newestKept = try trip("newest", days: [2], saved: 9)
    let pick = try #require(try pickUp([older, newer, newestKept]))
    #expect(pick.kind == .pickUp)
    #expect(pick.trip.id == "walked-mar9")
    #expect(pick.left == 5)
  }

  @Test func theSameLastWalkGoesToTheTripUpdatedLast() throws {
    var older = try walked("older", walkedOn: 9)
    older.updatedAt = try march(10)
    var newer = try walked("newer", walkedOn: 9)
    newer.updatedAt = try march(11)
    #expect(try pickUp([older, newer])?.trip.id == "newer")
    #expect(try pickUp([newer, older])?.trip.id == "newer")
  }

  @Test func aFinishedTripWithSkippedStopsNeverTakesIt() throws {
    var finished = try walked("finished", walkedOn: 9, open: 0, skipped: 2)
    finished.finishedAt = try march(9)
    let pick = try #require(try pickUp([finished, try trip("newest", days: [2], saved: 9)]))
    #expect(pick.kind == .latestKept)
    #expect(pick.trip.id == "newest")
  }

  @Test func aTripWithNothingLeftNeverTakesIt() throws {
    let seenAll = try walked("all", walkedOn: 9, open: 0)
    #expect(try pickUp([seenAll])?.kind == .latestKept)
  }

  @Test func ticksFromHistoryAloneDoNotCount() throws {
    var marked = try walked("marked", walkedOn: 9)
    for index in marked.days[0].stops.indices where marked.days[0].stops[index].status == .done {
      marked.days[0].stops[index].fromHistory = true
    }
    #expect(try pickUp([marked])?.kind == .latestKept)
  }

  @Test func aSharedTripOrADraftNeverTakesIt() throws {
    var shared = try walked("shared", walkedOn: 9)
    shared.owner = Loci_Social_PublicUser()
    var draft = try walked("draft", walkedOn: 9)
    draft.clearSavedAt()
    let pick = try #require(try pickUp([shared, draft, try trip("own", days: [2], saved: 9)]))
    #expect(pick.kind == .latestKept)
    #expect(pick.trip.id == "own")
  }

  @Test func withTheSwitchOffTheBandIsAsBefore() throws {
    let unfinished = try walked("walked", walkedOn: 9)
    let newest = try trip("newest", days: [2], saved: 9)
    let pick = try #require(try pickUp([unfinished, newest], progress: false))
    #expect(pick.kind == .latestKept)
    #expect(pick.trip.id == "newest")
  }

  @MainActor @Test func theHomeBandPassesTheSwitchOn() throws {
    let trips = [try walked("walked", walkedOn: 9), try trip("newest", days: [2], saved: 9)]
    let on = HomeTripBand(trips: trips, now: try at(20), calendar: utc, progress: true)
    #expect(on.continueTrip?.kind == .pickUp)
    let off = HomeTripBand(trips: trips, now: try at(20), calendar: utc, progress: false)
    #expect(off.continueTrip?.kind == .latestKept)
  }

  @MainActor @Test func thePickUpRowOpensTheTripOnOverviewAndNeverTheWalk() throws {
    let pickUpPick = try #require(try pickUp([try walked("walked-mar9", walkedOn: 9)]))
    let upcomingPick = try #require(try pickUp([try trip("soon", days: [25], saved: 1)]))
    let latestKeptPick = try #require(try pickUp([try trip("newer", days: [2], saved: 9)]))
    #expect(ContinueTripRow.route(for: pickUpPick) == .trip(id: "walked-mar9", showsOverview: true))
    #expect(ContinueTripRow.route(for: upcomingPick) == .trip(id: "soon"))
    #expect(ContinueTripRow.route(for: latestKeptPick) == .trip(id: "newer"))
  }
}
