import LociConnectProto
import Testing

@testable import loci

struct TripProgressGateTests {
  /// P1: a signed-out reader sees the stamp whenever the server sent a finish.
  @Test func aSignedOutReaderAlwaysSeesTheStamp() {
    #expect(TripProgressGate.stampShown(accountID: nil, switchOn: false))
    #expect(TripProgressGate.stampShown(accountID: "", switchOn: false))
    #expect(!TripProgressGate.stampShown(accountID: "u-1", switchOn: false))
    #expect(TripProgressGate.stampShown(accountID: "u-1", switchOn: true))
  }

  @Test func onlyTheOwnerOwnsATrip() {
    var trip = Loci_Trip_TripDraft()
    #expect(TripProgressGate.isOwner(trip))
    trip.owner = Loci_Social_PublicUser()
    #expect(!TripProgressGate.isOwner(trip))
  }
}
