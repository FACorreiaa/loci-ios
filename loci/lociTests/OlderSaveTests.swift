import Foundation
import LociConnectProto
import SwiftProtobuf
import Testing

@testable import loci

/// Opening an older save: the trip it became, or the save itself.
struct OlderSaveTests {
  @Test func opensTheTripItBecame() async {
    let id = await OlderSave.tripID(for: "b1") { $0 == "b1" ? "t9" : "" }
    #expect(id == "t9")
  }

  @Test func staysASaveWithNoTrip() async { #expect(await OlderSave.tripID(for: "b1") { _ in "" } == nil) }

  @Test func staysASaveWhenTheServerFails() async {
    let id = await OlderSave.tripID(for: "b1") { _ in throw APIError.custom("no such method") }
    #expect(id == nil)
  }

  @Test func staysASaveWhenTheServerIsSlow() async {
    let id = await OlderSave.tripID(for: "b1", within: .milliseconds(20)) { _ in
      try await Task.sleep(for: .seconds(60))
      return "t9"
    }
    #expect(id == nil)
  }

  @Test func inviteStamp() {
    let now = SharedStampTests.date(2026, 6, 1)
    var invite = Loci_Trip_TripInvitePreview()
    #expect(SharedStamp.text(invite, accountID: "u", switchOn: true, now: now, timeZone: .gmt) == nil)
    invite.finishedAt = Google_Protobuf_Timestamp(date: SharedStampTests.date(2026, 3, 3))
    invite.walkVisits = 2
    let text = SharedStamp.text(invite, accountID: "u", switchOn: true, now: now, timeZone: .gmt)
    #expect(text?.contains("3 Mar") == true || text?.contains("Mar 3") == true)
    #expect(text?.contains("2 visits") == true)
    #expect(SharedStamp.text(invite, accountID: "u", switchOn: false, now: now, timeZone: .gmt) == nil)
  }
}
