import Foundation
import LociConnectProto
import SwiftProtobuf
import SwiftUI
import Testing
import UIKit

@testable import loci

/// The trip header on Overview: what it says for a trip under way and a finished
/// one, who may pick up, and when it asks the server again.
@MainActor struct TripProgressHeaderTests {
  private let make = TripProgressTests()

  private func m(
    _ trip: Loci_Trip_TripDraft,
    statusOf: (String) -> LiveStopStatus? = { _ in nil },
    earned: [Loci_Achievement_AchievementSummary] = [],
    isOwner: Bool = true,
    progressOn: Bool = true,
    canPickUp: Bool = true,
    isPickedUp: Bool = false
  ) -> TripProgressHeaderModel {
    TripProgressHeaderModel(
      trip: trip,
      statusOf: statusOf,
      earned: earned,
      isOwner: isOwner,
      progressOn: progressOn,
      canPickUp: canPickUp,
      isPickedUp: isPickedUp,
      now: make.now,
      timeZone: make.utc
    )
  }

  // MARK: Trips

  private func trip(done: Int, of total: Int) -> Loci_Trip_TripDraft {
    make.trip([LiveDayFixtures.day("d1", (1...total).map { make.stop("s\($0)", $0 <= done ? .done : .open, at: $0 <= done ? make.mar3 : nil) })])
  }

  private var noTicks: Loci_Trip_TripDraft { trip(done: 0, of: 12) }
  private var sevenOfTwelve: Loci_Trip_TripDraft { trip(done: 7, of: 12) }
  private var twelveOfTwelveNoFinish: Loci_Trip_TripDraft { trip(done: 12, of: 12) }
  private var finished: Loci_Trip_TripDraft { make.finishedTrip() }
  private var finishedThreeSkipped: Loci_Trip_TripDraft { make.finishedTrip(skipped: 3, visits: 2) }

  private var earned: [Loci_Achievement_AchievementSummary] {
    var moment = Loci_Achievement_AchievementSummary()
    moment.title = "Unfinished Business"
    moment.kind = .moment
    var track = Loci_Achievement_AchievementSummary()
    track.title = "Trailhead"
    track.kind = .track
    track.tier = .silver
    return [moment, track]
  }

  // MARK: While the walk runs

  @Test func theWayBackStaysWithNothingLeftAndWithTheSwitchOff() {
    #expect(m(twelveOfTwelveNoFinish, isPickedUp: true).offersPickUp)
    #expect(!m(twelveOfTwelveNoFinish).offersPickUp)

    let off = m(finishedThreeSkipped, earned: earned, progressOn: false, isPickedUp: true)
    #expect(off.offersPickUp)
    #expect(!off.isEmpty)
    #expect(off.line == nil && off.stamp == nil && off.earned == nil, "the button and nothing else")
    #expect(m(finishedThreeSkipped, earned: earned, progressOn: false).isEmpty)
    #expect(!m(sevenOfTwelve, isOwner: false, isPickedUp: true).offersPickUp)
  }

  // MARK: What it says

  @Test func nothingToSayDrawsNothing() {
    #expect(m(noTicks).isEmpty)
    // Nothing to pick up from, so no button without its line.
    #expect(!m(noTicks).offersPickUp)
    #expect(m(sevenOfTwelve, progressOn: false).isEmpty)
    #expect(m(finished, earned: earned, progressOn: false).isEmpty)
    #expect(!m(sevenOfTwelve, progressOn: false).offersPickUp)
  }

  @Test func underWayTheCountTheLastWalkAndPickUp() {
    let h = m(sevenOfTwelve)
    #expect(h.line == "7 of 12 seen · last walked 3 Mar")
    #expect(h.stamp == nil)
    #expect(h.left == 5)
    #expect(h.offersPickUp)
    #expect(!h.isEmpty)
  }

  @Test func aShownTickMovesTheCount() {
    #expect(m(sevenOfTwelve, statusOf: { $0 == "s8" ? .done : nil }).line?.hasPrefix("8 of 12 seen") == true)
    // The trip in hand may still say done for a stop shown as open again.
    #expect(m(sevenOfTwelve, statusOf: { $0 == "s7" ? .open : nil }).line?.hasPrefix("6 of 12 seen") == true)
  }

  @Test func aShownTickMovesTheStampsTail() {
    let h = m(finishedThreeSkipped, statusOf: { $0 == "k0" ? .done : nil })
    #expect(h.stamp?.tail == "2 left")
    #expect(h.left == 2)
  }

  @Test func noPickUpWithNothingLeftOrForSomeoneWhoCannotWalkIt() {
    #expect(!m(twelveOfTwelveNoFinish).offersPickUp)
    #expect(!m(finished).offersPickUp)
    #expect(!m(sevenOfTwelve, isOwner: false).offersPickUp)
    #expect(!m(sevenOfTwelve, canPickUp: false).offersPickUp)
  }

  @Test func aMemberStillSeesTheLineAndTheStamp() {
    #expect(m(sevenOfTwelve, isOwner: false).line == "7 of 12 seen · last walked 3 Mar")
    #expect(m(finishedThreeSkipped, isOwner: false).stamp?.text == "Finished 3 Mar · over 2 visits")
  }

  @Test func finishedTheStampWhatIsLeftAndNoCountLine() {
    let h = m(finishedThreeSkipped)
    #expect(h.stamp == TripStamp(text: "Finished 3 Mar · over 2 visits", tail: "3 left"))
    #expect(h.line == nil)
    #expect(h.offersPickUp)
  }

  @Test func earnedHereIsTheOwnersOnly() {
    #expect(m(finished, earned: earned).earned == "Earned here: Unfinished Business · Trailhead Silver")
    #expect(m(finished, earned: earned, isOwner: false).earned == nil)
  }

  // MARK: When it asks

  /// Overview's list with nothing in the header yet, on screen: the read is the
  /// list's, so it is made all the same, and again once per invalidation.
  /// The limit only ends a hang. It counts the wait for the main actor too, which took over 3 minutes on CI.
  @Test(.timeLimit(.minutes(10))) func progressIsReadWithAnEmptyHeaderAndOnceMorePerTick() async throws {
    let reads = Gate()
    let live = live(noTicks, reads: reads)
    let window = try show(live, isOwner: true)
    defer { window.isHidden = true }

    await reads.arrived(1)
    live.progress.invalidate()
    await reads.arrived(2)
    live.progress.invalidate()
    await reads.arrived(3)
    try await Task.sleep(for: .milliseconds(200))
    #expect(await reads.arrivals == 3)
  }

  @Test func nothingIsReadForAMemberOrWithTheSwitchOff() async throws {
    let reads = Gate()
    let off = live(sevenOfTwelve, reads: reads, progressOn: false)
    let shared = live(sevenOfTwelve, reads: reads)
    let windows = [try show(off, isOwner: true), try show(shared, isOwner: false)]
    defer { windows.forEach { $0.isHidden = true } }
    try await Task.sleep(for: .milliseconds(200))
    off.progress.invalidate()
    shared.progress.invalidate()
    try await Task.sleep(for: .milliseconds(200))
    #expect(await reads.arrivals == 0)
  }

  private func live(_ trip: Loci_Trip_TripDraft, reads: Gate, progressOn: Bool = true) -> TripOverviewLive {
    let client = TripProgressClient(
      get: { _ throws(TripRPCError) in
        await reads.pass()
        return Loci_Gamification_GetTripProgressResponse()
      },
      markSeen: { _, _ throws(TripRPCError) in Loci_Gamification_MarkSeenStopsResponse() },
      completeDay: { _, _ throws(TripRPCError) in Loci_Gamification_CompleteTripDayResponse() }
    )
    return TripOverviewLive(
      trip: { trip },
      reload: {},
      status: { _ in nil },
      ticks: { _ in nil },
      markAnywhere: { _, _ in },
      progressOn: { progressOn },
      progress: TripProgressModel(tripID: trip.id, client: client, switchOn: { progressOn }, noteOff: {}),
      onPickUp: nil
    )
  }

  private func show(_ live: TripOverviewLive, isOwner: Bool) throws -> UIWindow {
    let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    window.rootViewController = UIHostingController(
      rootView: List { TripProgressHeader(live: live, isOwner: isOwner) }.readsTripProgress(live, isOwner: isOwner)
    )
    window.isHidden = false
    return window
  }
}
