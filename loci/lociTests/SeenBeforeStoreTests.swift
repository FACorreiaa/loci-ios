import Connect
import Foundation
import LociConnectProto
import SwiftProtobuf
import Testing

@testable import loci

/// "Mark them seen" over the real store: what the phone shows and what Undo does
/// whether or not the trip can be read again.
@MainActor struct SeenBeforeStoreTests {
  private typealias Fixtures = LiveDayFixtures

  @MainActor private final class Days {
    var stamped: [String] = []
  }

  @MainActor private struct Rig {
    let model: TripScreenModel
    let server: FakeTripServer
    let marks: FakeMarks
    let outbox: StopMarkOutbox
    let days: Days
    let toasts: ActionToastCenter

    var store: LiveDayStore { get throws { try #require(model.store) } }
    var live: TripOverviewLive { get throws { try #require(model.overviewLive) } }

    func mark(_ ids: [String]) async throws -> String? {
      await model.progress.load(isOwner: true)
      return await SeenBeforeLine.mark(ids, live: try live, toasts: toasts, feedback: PointsFeedback())
    }

    func note(_ id: String) throws -> String? {
      let stop = try #require(try live.trip().days.flatMap(\.stops).first { $0.id == id })
      return try live.note(for: stop, isOwner: true)
    }

    func sent() async -> [String] {
      await marks.sent.map { "\($0.stopID):\($0.status)" }
    }
  }

  private var trip: Loci_Trip_TripDraft {
    var trip = Fixtures.trip([
      Fixtures.day("d1", [Fixtures.stop("a", status: .done), Fixtures.stop("b", north: 1)]),
      Fixtures.day("d2", [Fixtures.stop("c", north: 2), Fixtures.stop("d", north: 3)], number: 2),
    ])
    trip.savedAt = .init(date: .now)
    return trip
  }

  /// The server marks `marks` of whatever it is asked for, on the trip it keeps.
  private func rig(marking marked: [String] = ["b", "c"]) async -> Rig {
    let trip = trip
    let suite = UserDefaults(suiteName: "seen-before-\(UUID().uuidString)") ?? .standard
    let server = FakeTripServer(trip)
    let marks = FakeMarks()
    let outbox = StopMarkOutbox(defaults: suite)
    let days = Days()
    var environment = LiveDayEnvironment(
      loadTrip: { _ in trip },
      client: server.client,
      marks: marks.client,
      cache: RouteLegCache(directions: FakeDirections().closure, pacing: .init(limit: 10_000)),
      preferences: OriginStore(defaults: suite),
      outbox: outbox,
      ledger: StopVisitLedger(defaults: suite),
      accountID: { "me" },
      location: .fixed(.denied, access: .denied),
      tripCache: nil
    )
    environment.tripProgress = { true }
    environment.refreshLists = {}
    environment.progress = TripProgressClient(
      get: { _ throws(TripRPCError) in
        var response = Loci_Gamification_GetTripProgressResponse()
        response.seenBefore = ["b", "c", "d"].map { id in
          var seen = Loci_Gamification_SeenStop()
          seen.stopID = id
          return seen
        }
        return response
      },
      markSeen: { _, _ throws(TripRPCError) in
        await server.change { trip in
          for day in trip.days.indices {
            for index in trip.days[day].stops.indices where marked.contains(trip.days[day].stops[index].id) {
              trip.days[day].stops[index].status = .done
              trip.days[day].stops[index].fromHistory = true
              trip.days[day].stops[index].statusAt = .init(date: .now)
            }
          }
        }
        var response = Loci_Gamification_MarkSeenStopsResponse()
        response.markedStopIds = marked
        return response
      },
      completeDay: { _, day throws(TripRPCError) in
        await MainActor.run { days.stamped.append(day) }
        return Loci_Gamification_CompleteTripDayResponse()
      }
    )
    let model = TripScreenModel(
      tripID: trip.id,
      environment: environment,
      highlights: TripEditHighlights(sleep: { try? await Task.sleep(for: $0) }),
      feedback: PointsFeedback(),
      resumeLeftCity: { _ in nil }
    )
    await model.load()
    let toasts = ActionToastCenter(
      sleep: { _ in try await Task.sleep(for: .seconds(600)) }, isVoiceOverRunning: { false }, announce: { _ in }
    )
    return Rig(model: model, server: server, marks: marks, outbox: outbox, days: days, toasts: toasts)
  }

  private let offline = TripRPCError(code: .unavailable, message: "")

  // MARK: The trip cannot be read again

  @Test func theMarkedStopsShowAsSeenAndUndoReopensExactlyThem() async throws {
    let rig = await rig()
    await rig.server.failNextGets([offline])

    #expect(try await rig.mark(["b", "c", "d"]) == nil)

    for id in ["b", "c"] {
      #expect(try rig.store.status(ofStop: id) == .done)
      #expect(try rig.note(id) == "Seen before")
    }
    #expect(try rig.store.status(ofStop: "d") == .open)

    await rig.toasts.performAction()

    #expect(await rig.sent() == ["b:open", "c:open"])
    #expect(try rig.store.status(ofStop: "b") == .open)
  }

  @Test func offlineTheUndoIsKeptAndSentLater() async throws {
    let rig = await rig()
    await rig.server.failNextGets([offline])
    await rig.marks.failAlways(offline)
    _ = try await rig.mark(["b", "c"])

    await rig.toasts.performAction()

    let kept = rig.outbox.marks(accountID: "me", tripID: "t1", now: .now)
    #expect(kept.map(\.stopID).sorted() == ["b", "c"])
    #expect(kept.allSatisfy { $0.status == .open })
    #expect(try rig.store.status(ofStop: "b") == .open)

    await rig.marks.failAlways(nil)
    try await rig.store.flushTicks()

    #expect(await rig.sent().sorted() == ["b:open", "c:open"])
    #expect(rig.outbox.marks(accountID: "me", tripID: "t1", now: .now).isEmpty)
  }

  @Test func aStopSkippedEarlierShowsAsSeenAndUndoReopensIt() async throws {
    let rig = await rig()
    try await rig.live.markAnywhere("b", .skipped)
    await rig.server.failNextGets([offline])

    _ = try await rig.mark(["b", "c"])

    #expect(try rig.store.status(ofStop: "b") == .done)
    #expect(try rig.note("b") == "Seen before")
    await rig.toasts.performAction()
    #expect(await rig.sent() == ["b:skipped", "b:open", "c:open"])
  }

  @Test func aTickNotSentYetKeepsShowing() async throws {
    let rig = await rig()
    await rig.marks.failAlways(offline)
    try await rig.live.markAnywhere("b", .done)
    try await rig.live.markAnywhere("c", .skipped)
    await rig.server.failNextGets([offline])

    _ = try await rig.mark(["b", "c"])

    #expect(try rig.store.status(ofStop: "b") == .done)
    #expect(try rig.note("b") == "Walked")
    #expect(try rig.store.status(ofStop: "c") == .skipped)
    #expect(rig.outbox.marks(accountID: "me", tripID: "t1", now: .now).map(\.stopID).sorted() == ["b", "c"])
  }

  /// What was written on the phone is not the server's word: no day is stamped from it.
  @Test func noDayIsHealedFromStopsTheTripWasNotReadFor() async throws {
    let rig = await rig(marking: ["b", "c", "d"])
    await rig.server.failNextGets([offline])
    _ = try await rig.mark(["b", "c", "d"])

    await rig.model.loadProgress()
    #expect(rig.days.stamped.isEmpty)

    // Read since: healed as before.
    try await rig.store.reload()
    await rig.model.loadProgress()
    #expect(rig.days.stamped == ["d1", "d2"])
  }

  // MARK: The trip is read again

  @Test func readAgainTheTripIsTheServers() async throws {
    let rig = await rig()

    _ = try await rig.mark(["b", "c"])

    let server = await rig.server.trip
    #expect(try rig.store.trip == server)
    #expect(try rig.note("b") == "Seen before")
    await rig.model.loadProgress()
    #expect(rig.days.stamped.isEmpty, "d is still open")
    await rig.toasts.performAction()
    #expect(await rig.sent() == ["b:open", "c:open"])
  }

  /// None marked: the phone offered stops the server has otherwise, seen on the web since.
  @Test func markedNoneReadsTheTripAgain() async throws {
    let rig = await rig(marking: [])
    await rig.server.change { $0.days[0].stops[1].status = .done }
    #expect(try rig.store.status(ofStop: "b") == .open)

    #expect(try await rig.mark(["b"]) == nil)

    #expect(rig.toasts.current == nil)
    #expect(try rig.store.status(ofStop: "b") == .done)
  }
}
