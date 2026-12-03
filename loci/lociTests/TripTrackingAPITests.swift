import Foundation
import LociConnectProto
import Testing

@testable import loci

struct TripTrackingAPITests {
  @Test func requestsCarryBaseVersion() {
    #expect(TripTrackingAPI.renameRequest(tripID: "t", title: "Rome", baseVersion: 4).baseVersion == 4)
    #expect(TripTrackingAPI.renameRequest(tripID: "t", title: "Rome", baseVersion: 4).title == "Rome")
    let add = TripTrackingAPI.addDayRequest(tripID: "t", afterDayID: "d1", baseVersion: 5)
    #expect(add.baseVersion == 5)
    #expect(add.afterDayID == "d1")
    #expect(!TripTrackingAPI.addDayRequest(tripID: "t", afterDayID: nil, baseVersion: 5).hasAfterDayID)
    let remove = TripTrackingAPI.removeDayRequest(tripID: "t", dayID: "d2", baseVersion: 6)
    #expect(remove.baseVersion == 6)
    #expect(remove.dayID == "d2")
    let note = TripTrackingAPI.setStopNoteRequest(tripID: "t", stopID: "s", note: "Book ahead", baseVersion: 7)
    #expect(note.baseVersion == 7)
    #expect(note.note == "Book ahead")
    #expect(note.stopID == "s")
    let restore = TripTrackingAPI.restoreVersionRequest(tripID: "t", version: 2, baseVersion: 8)
    #expect(restore.baseVersion == 8)
    #expect(restore.version == 2)
  }

  @Test func listSendsFilterAndIncludeMember() {
    let request = TripTrackingAPI.listRequest(filter: .drafts, includeMember: false)
    #expect(request.filter == .drafts)
    #expect(!request.includeMember)
    #expect(request.pagination.page == 1)
    #expect(request.pagination.pageSize == 50)
    #expect(TripTrackingAPI.listRequest(filter: .unspecified, includeMember: true).includeMember)
  }

  @Test func versionsAskForPageOneOfFifty() {
    let request = TripTrackingAPI.versionsRequest(tripID: "t")
    #expect(request.tripID == "t")
    #expect(request.pagination.page == 1)
    #expect(request.pagination.pageSize == 50)
  }
}
