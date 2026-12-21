import Connect
import Foundation
import LociConnectProto
import SwiftProtobuf
import Testing

@testable import loci

/// The trip screen as trip progress opens it.
@MainActor struct TripScreenProgressTests {
  private typealias Fixtures = LiveDayFixtures

  private struct Rig {
    let model: TripScreenModel
    let server: FakeTripServer
    let marks: FakeMarks
    let progress: FakeProgress
  }

  private func rig(_ trip: Loci_Trip_TripDraft, opensOn tab: TripScreenModel.Tab? = nil) -> Rig {
    let suite = UserDefaults(suiteName: "trip-screen-progress-\(UUID().uuidString)") ?? .standard
    let directions = FakeDirections()
    let server = FakeTripServer(trip)
    let marks = FakeMarks()
    let progress = FakeProgress()
    var environment = LiveDayEnvironment(
      loadTrip: { _ in trip },
      client: server.client,
      marks: marks.client,
      cache: RouteLegCache(directions: directions.closure, pacing: .init(limit: 10_000)),
      preferences: OriginStore(defaults: suite),
      outbox: StopMarkOutbox(defaults: suite),
      ledger: StopVisitLedger(defaults: suite),
      accountID: { "me" },
      location: .fixed(.denied, access: .denied),
      tripCache: LocalCache(root: FileManager.default.temporaryDirectory.appending(path: "trip-screen-progress-\(UUID().uuidString)"))
    )
    environment.tripProgress = { true }
    environment.refreshLists = {}
    environment.progress = progress.client
    let model = TripScreenModel(
      tripID: trip.id,
      opensOn: tab,
      environment: environment,
      highlights: TripEditHighlights(sleep: { try? await Task.sleep(for: $0) }),
      feedback: PointsFeedback()
    )
    return Rig(model: model, server: server, marks: marks, progress: progress)
  }

  @Test func aTripOpenedFromTheBandLandsOnOverviewNotDayOne() async {
    var first = Fixtures.day("d1", [Fixtures.stop("a", status: .done), Fixtures.stop("b", north: 1)])
    first.date = Google_Protobuf_Timestamp(date: Date(timeIntervalSinceNow: -30 * 86_400))
    let trip = Fixtures.trip([first])
    // Without the link's side, this past trip opens on its Day.
    #expect(LiveDayFormat.opening(for: trip) == .day(id: "d1"))

    let model = rig(trip, opensOn: .overview).model
    await model.load()

    #expect(model.tab == .overview)
    #expect(model.store != nil, "the Day is still one tab away")
  }

  // MARK: The finish heal

  @Test func aTripEditedWhileTheScreenWasCoveredIsNotHealedFromTheOlderAnswer() async throws {
    // All seen, never stamped: the answer the heal would run on.
    let rig = rig(Fixtures.trip([Fixtures.day("d1", [Fixtures.stop("a", status: .done)])]))
    await rig.model.load()
    await rig.progress.gate.hold()
    let covered = Task { await rig.model.loadProgress() }
    await rig.progress.gate.arrived(1)
    covered.cancel()
    await rig.progress.gate.open()
    await covered.value

    // A stop nobody has walked joins the day meanwhile.
    await rig.server.editElsewhere { $0.days[0].stops.append(Fixtures.stop("b", north: 1)) }
    let store = try #require(rig.model.store)
    await store.reload()
    #expect(store.queue.server.version == 2)

    await rig.model.load()
    await rig.model.loadProgress()
    #expect(await rig.progress.completeDayCalls.isEmpty)
    #expect(await rig.progress.reads == 2, "progress is still read on return")
  }
}

/// GetTripProgress held at a gate, and the days the heal asked to stamp.
private actor FakeProgress {
  let gate = Gate()
  private(set) var reads = 0
  private(set) var completeDayCalls: [String] = []

  nonisolated var client: TripProgressClient {
    TripProgressClient(
      get: { _ throws(TripRPCError) in try await self.read() },
      markSeen: { _, _ throws(TripRPCError) in Loci_Gamification_MarkSeenStopsResponse() },
      completeDay: { _, day, _ throws(TripRPCError) in await self.stamp(day) }
    )
  }

  /// A cancelled call fails, as the real one does.
  private func read() async throws(TripRPCError) -> Loci_Gamification_GetTripProgressResponse {
    reads += 1
    await gate.pass()
    if Task.isCancelled { throw TripRPCError(code: .canceled, message: "") }
    return Loci_Gamification_GetTripProgressResponse()
  }

  private func stamp(_ day: String) -> Loci_Gamification_CompleteTripDayResponse {
    completeDayCalls.append(day)
    return Loci_Gamification_CompleteTripDayResponse()
  }
}
