import Foundation
import LociConnectProto
import SwiftProtobuf
import Testing

@testable import loci

/// The trip screen as trip progress opens it.
@MainActor struct TripScreenProgressTests {
  private typealias Fixtures = LiveDayFixtures

  @Test func aTripOpenedFromTheBandLandsOnOverviewNotDayOne() async {
    var first = Fixtures.day("d1", [Fixtures.stop("a", status: .done), Fixtures.stop("b", north: 1)])
    first.date = Google_Protobuf_Timestamp(date: Date(timeIntervalSinceNow: -30 * 86_400))
    let trip = Fixtures.trip([first])
    // Without the link's side, this past trip opens on its Day.
    #expect(LiveDayFormat.opening(for: trip) == .day(id: "d1"))

    let suite = UserDefaults(suiteName: "trip-screen-progress-\(UUID().uuidString)") ?? .standard
    let directions = FakeDirections()
    var environment = LiveDayEnvironment(
      loadTrip: { _ in trip },
      client: FakeTripServer(trip).client,
      marks: FakeMarks().client,
      cache: RouteLegCache(directions: directions.closure, pacing: .init(limit: 10_000)),
      preferences: OriginStore(defaults: suite),
      outbox: StopMarkOutbox(defaults: suite),
      ledger: StopVisitLedger(defaults: suite),
      accountID: { "me" },
      location: .fixed(.denied, access: .denied),
      tripCache: LocalCache(root: FileManager.default.temporaryDirectory.appending(path: "trip-screen-progress-\(UUID().uuidString)"))
    )
    environment.tripProgress = { true }
    let model = TripScreenModel(
      tripID: trip.id,
      opensOn: .overview,
      environment: environment,
      highlights: TripEditHighlights(sleep: { try? await Task.sleep(for: $0) }),
      feedback: PointsFeedback()
    )
    await model.load()

    #expect(model.tab == .overview)
    #expect(model.store != nil, "the Day is still one tab away")
  }
}
