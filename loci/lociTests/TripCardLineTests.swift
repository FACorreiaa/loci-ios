import Foundation
import LociConnectProto
import SwiftProtobuf
import Testing

@testable import loci

/// The progress line of a trip row in My trips and Saved.
struct TripCardLineTests {
  private let utc = TimeZone(identifier: "UTC") ?? .gmt
  private let now = Date(timeIntervalSince1970: 1_800_000_000)

  private func trip(seen: Int, of total: Int) -> Loci_Trip_TripDraft {
    let stops = (0..<total).map { index in
      LiveDayFixtures.stop("s\(index)", status: index < seen ? .done : .unspecified)
    }
    return LiveDayFixtures.trip([LiveDayFixtures.day("d1", stops)])
  }

  @Test func theCardLineFollowsTheSwitch() {
    let sevenOfTwelve = trip(seen: 7, of: 12)
    var memberTrip = trip(seen: 2, of: 4)
    memberTrip.owner.id = "someone-else"
    #expect(TripRowLabel.progressLine(sevenOfTwelve, progressOn: true, now: now, timeZone: utc) == "7 of 12 seen")
    #expect(TripRowLabel.progressLine(sevenOfTwelve, progressOn: false, now: now, timeZone: utc) == nil)
    #expect(TripRowLabel.progressLine(memberTrip, progressOn: true, now: now, timeZone: utc) == "2 of 4 seen")
  }

  @Test func aTripWithNoTicksHasNoLine() {
    #expect(TripRowLabel.progressLine(trip(seen: 0, of: 4), progressOn: true, now: now, timeZone: utc) == nil)
  }
}
