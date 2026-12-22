import Connect
import Foundation
import LociConnectProto
import SwiftProtobuf
import Testing

@testable import loci

/// "Been here" and "Seen before" on Overview's rows, and "Mark them seen".
@MainActor struct SeenBeforeTests {
  private typealias Fixtures = LiveDayFixtures

  private static let mar2026 = Date(timeIntervalSince1970: 1_773_576_000)  // 15 Mar 2026, UTC

  /// a was seen before and is done; b and d are open, c was skipped.
  private static var trip: Loci_Trip_TripDraft {
    var a = Fixtures.stop("a", status: .done)
    a.fromHistory = true
    return Fixtures.trip([
      Fixtures.day("d1", [a, Fixtures.stop("b"), Fixtures.stop("c", status: .skipped)]),
      Fixtures.day("d2", [Fixtures.stop("d")], number: 2),
    ])
  }

  /// The Day behind Overview, as far as the line and the notes go.
  @MainActor private final class Screen {
    var trip = SeenBeforeTests.trip
    var shown: [String: LiveStopStatus] = [:]
    var reloads = 0
    var reopened: [String] = []
    /// What the next read of the trip says of the stops the server marked.
    var marked: [String] = []

    func reload() {
      reloads += 1
      for day in trip.days.indices {
        for index in trip.days[day].stops.indices where marked.contains(trip.days[day].stops[index].id) {
          trip.days[day].stops[index].status = .done
          trip.days[day].stops[index].fromHistory = true
        }
      }
    }
  }

  private func live(
    _ screen: Screen,
    progressOn: Bool = true,
    answer: Loci_Gamification_MarkSeenStopsResponse = .init(),
    failure: TripRPCError? = nil
  ) async -> TripOverviewLive {
    screen.marked = answer.markedStopIds
    var get = Loci_Gamification_GetTripProgressResponse()
    get.seenBefore = ["a", "b", "c", "d"].map { id in
      var seen = Loci_Gamification_SeenStop()
      seen.stopID = id
      if id != "c" { seen.visitedAt = .init(date: Self.mar2026) }
      return seen
    }
    let client = TripProgressClient(
      get: { [get] _ throws(TripRPCError) in get },
      markSeen: { _, _ throws(TripRPCError) in
        if let failure { throw failure }
        return answer
      },
      completeDay: { _, _ throws(TripRPCError) in Loci_Gamification_CompleteTripDayResponse() }
    )
    let progress = TripProgressModel(tripID: "t1", client: client, switchOn: { true }, noteOff: {})
    await progress.load(isOwner: true)
    return TripOverviewLive(
      trip: { screen.trip },
      reload: { screen.reload() },
      status: { screen.shown[$0] },
      ticks: { _ in nil },
      markAnywhere: { id, status in
        if status == .open { screen.reopened.append(id) }
      },
      progressOn: { progressOn },
      progress: progress,
      onPickUp: nil
    )
  }

  private func response(_ marked: [String], tripFinished: Bool = false, days: Int32 = 0) -> Loci_Gamification_MarkSeenStopsResponse {
    var response = Loci_Gamification_MarkSeenStopsResponse()
    response.markedStopIds = marked
    response.tripFinished = tripFinished
    response.daysFinished = days
    return response
  }

  private func toasts() -> ActionToastCenter {
    ActionToastCenter(sleep: { _ in try await Task.sleep(for: .seconds(600)) }, isVoiceOverRunning: { false }, announce: { _ in })
  }

  private func stop(_ id: String) -> Loci_Trip_TripStop {
    Self.trip.days.flatMap(\.stops).first { $0.id == id } ?? Fixtures.stop(id)
  }

  // MARK: Which stops

  @Test func onlyStopsStillOpenOrSkippedAsShownAreOffered() {
    let seen: [String: Date?] = ["a": Self.mar2026, "b": Self.mar2026, "c": nil, "gone": Self.mar2026]
    #expect(SeenBefore.stopIDs(trip: Self.trip, seen: seen, statusOf: { _ in nil }) == ["b", "c"])
    #expect(SeenBefore.stopIDs(trip: Self.trip, seen: seen, statusOf: { $0 == "b" ? .done : nil }) == ["c"])
    #expect(SeenBefore.stopIDs(trip: Self.trip, seen: seen, statusOf: { $0 == "a" ? .open : nil }) == ["a", "b", "c"])
  }

  // MARK: Notes

  @Test func theNoteFollowsTheSwitchAndTheOwner() async {
    let screen = Screen()
    let off = await live(screen, progressOn: false)
    #expect(off.note(for: stop("b"), isOwner: true) == nil)
    #expect(off.note(for: stop("a"), isOwner: true) == nil)
    let on = await live(screen)
    #expect(on.note(for: stop("b"), isOwner: true) == "Been here · Mar 2026")
    #expect(on.note(for: stop("b"), isOwner: false) == nil)
    #expect(on.note(for: stop("c"), isOwner: true) == "Skipped · Been here")
    #expect(on.note(for: stop("c"), isOwner: false) == "Skipped")
    #expect(on.note(for: stop("a"), isOwner: true) == "Seen before")
    #expect(on.note(for: stop("a"), isOwner: false) == "Walked")
    screen.shown = ["a": .open, "b": .done]
    #expect(on.note(for: stop("a"), isOwner: true) == "Been here · Mar 2026")
    #expect(on.note(for: stop("b"), isOwner: true) == "Walked")
  }

  /// Overview's own copy may be older than the store's: the note is read from the store's.
  @Test func theNoteReadsTheStopAsTheStoreHasIt() async {
    let screen = Screen()
    let live = await live(screen)
    var stale = stop("a")
    stale.status = .unspecified
    stale.fromHistory = false
    #expect(live.note(for: stale, isOwner: true) == "Seen before")
  }

  // MARK: Mark them seen

  @Test func theToastCountsWhatTheServerMarkedAndUndoReopensExactlyThose() async {
    let screen = Screen()
    let toasts = toasts()
    let live = await live(screen, answer: response(["b", "c"]))

    let error = await SeenBeforeLine.mark(["b", "c", "d"], live: live, toasts: toasts, feedback: PointsFeedback())

    #expect(error == nil)
    #expect(screen.reloads == 1)
    #expect(toasts.current?.message == "2 marked seen")
    #expect(toasts.current?.actionTitle == "Undo")
    await toasts.performAction()
    #expect(screen.reopened == ["b", "c"])
  }

  /// A tick made by hand since: skipped, or walked, which ends `fromHistory`.
  @Test func undoLeavesAStopChangedByHandSince() async {
    let screen = Screen()
    let toasts = toasts()
    let live = await live(screen, answer: response(["b", "c", "d"]))
    _ = await SeenBeforeLine.mark(["b", "c", "d"], live: live, toasts: toasts, feedback: PointsFeedback())

    screen.shown["b"] = .skipped
    screen.trip.days[0].stops[2].fromHistory = false  // c, walked since
    await toasts.performAction()

    #expect(screen.reopened == ["d"])
  }

  @Test func noneMarkedIsNoToast() async {
    let screen = Screen()
    let toasts = toasts()
    let error = await SeenBeforeLine.mark(["b"], live: await live(screen), toasts: toasts, feedback: PointsFeedback())
    #expect(error == nil)
    #expect(toasts.current == nil)
    #expect(screen.reloads == 0)
  }

  @Test func aFailureSaysNothingWasChanged() async {
    let screen = Screen()
    let toasts = toasts()
    let failing = await live(screen, failure: TripRPCError(code: .unavailable, message: ""))
    let error = await SeenBeforeLine.mark(["b"], live: failing, toasts: toasts, feedback: PointsFeedback())
    #expect(error == "We couldn't mark those places. Nothing was changed.")
    #expect(toasts.current == nil)
  }

  @Test func aServerWithoutTheCallSaysNothing() async {
    let toasts = toasts()
    let live = await live(Screen(), failure: TripRPCError(code: .unimplemented, message: ""))
    #expect(await SeenBeforeLine.mark(["b"], live: live, toasts: toasts, feedback: PointsFeedback()) == nil)
    #expect(toasts.current == nil)
  }

  @Test func aBulkMarkThatFinishesTheTripSaysItOnceAndNoDay() async {
    let feedback = PointsFeedback()
    let live = await live(Screen(), answer: response(["b", "c", "d"], tripFinished: true, days: 2))

    _ = await SeenBeforeLine.mark(["b", "c", "d"], live: live, toasts: toasts(), feedback: feedback)

    #expect(feedback.current?.label == "Trip finished")
    feedback.dismiss()
    #expect(feedback.current == nil)
  }
}
