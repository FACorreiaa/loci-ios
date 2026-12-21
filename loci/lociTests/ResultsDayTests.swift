import Connect
import Foundation
import LociConnectProto
import Testing

@testable import loci

/// What a search's page shows: the answer, or the day of the trip behind it.
@MainActor @Suite(.serialized) struct ResultsDayTests {
  private typealias Fixtures = LiveDayFixtures

  private actor Calls {
    private(set) var sessions: [String] = []
    private(set) var trips: [String] = []

    func session(_ id: String) { sessions.append(id) }
    func trip(_ id: String) { trips.append(id) }
  }

  private struct Rig {
    let day: ResultsDay
    let calls: Calls
    let server: FakeTripServer
  }

  private func rig(_ trip: Loci_Trip_TripDraft? = nil, hasTrip: Bool = true, account: String = "me") -> Rig {
    let trip = trip ?? Fixtures.trip(stops: ["a", "b"])
    let suite = UserDefaults(suiteName: "results-day-\(UUID().uuidString)") ?? .standard
    let server = FakeTripServer(trip)
    let calls = Calls()
    let directions = FakeDirections()
    var client = server.client
    client.tripForSession = { id throws(TripRPCError) in
      await calls.session(id)
      return hasTrip ? trip : nil
    }
    let environment = LiveDayEnvironment(
      loadTrip: { id in
        await calls.trip(id)
        var trip = await server.trip
        trip.id = id
        return trip
      },
      client: client,
      marks: FakeMarks().client,
      cache: RouteLegCache(directions: directions.closure, pacing: .init(limit: 10_000)),
      preferences: OriginStore(defaults: suite),
      outbox: StopMarkOutbox(defaults: suite),
      accountID: { account },
      location: .fixed(.denied, access: .denied),
      tripCache: nil
    )
    return Rig(day: ResultsDay(environment: environment), calls: calls, server: server)
  }

  private func state(
    tripID: String? = "t1",
    session: String? = "s1",
    status: SearchState.Status = .completed,
    destination: SearchDestination = .itinerary
  ) -> SearchState {
    var state = SearchState()
    state.status = status
    state.sessionId = session
    state.savedTripID = tripID
    state.destination = destination
    state.itinerary = Loci_Chat_AiCityResponse()
    return state
  }

  @Test func staysTheAnswerWhileItStreamsAndUntilTheTripHasLoaded() async {
    let rig = rig()
    let streaming = state(status: .streaming)
    await rig.day.load(streaming) { false }
    #expect(rig.day.screen(streaming) == .page)
    #expect(await rig.calls.trips.isEmpty)

    let finished = state()
    #expect(rig.day.screen(finished) == .page)
    await rig.day.load(finished) { false }
    #expect(rig.day.screen(finished) == .day)
    // A follow-up streaming into the same page: the answer again.
    #expect(rig.day.screen(streaming) == .page)
  }

  @Test func theDayOpensWithoutWaitingForTripProgress() async {
    let gate = Gate()
    await gate.hold()
    var environment = rig().day.environment
    environment.tripProgress = { true }
    environment.progress = TripProgressClient(
      get: { _ throws(TripRPCError) in
        await gate.pass()
        return Loci_Gamification_GetTripProgressResponse()
      },
      markSeen: { _, _ throws(TripRPCError) in Loci_Gamification_MarkSeenStopsResponse() },
      completeDay: { _, _, _ throws(TripRPCError) in Loci_Gamification_CompleteTripDayResponse() }
    )
    let day = ResultsDay(environment: environment)
    let loading = Task { await day.load(state()) { false } }
    #expect(await LiveDayTestSupport.eventually { day.screen(state()) == .day })
    // The page shows no progress, so it asks for none.
    #expect(await gate.arrivals == 0)
    await gate.open()
    await loading.value
  }

  @Test func findsTheTripByItsSessionWhenTheAnswerDoesNotNameIt() async {
    let rig = rig()
    await rig.day.load(state(tripID: nil)) { false }
    #expect(await rig.calls.sessions == ["s1"])
    #expect(rig.day.screen(state(tripID: nil)) == .day)
  }

  @Test func withNoTripBehindItThePageStaysAsItWas() async {
    let rig = rig(hasTrip: false)
    await rig.day.load(state(tripID: nil)) { false }
    #expect(rig.day.screen(state(tripID: nil)) == .page)
  }

  @Test func signedOutNothingIsAsked() async {
    let rig = rig(account: "")
    await rig.day.load(state()) { false }
    #expect(rig.day.screen(state()) == .page)
    #expect(await rig.calls.trips.isEmpty)
  }

  @Test func onlyOneCitysItineraryHasADay() {
    #expect(ResultsDay.key(state(destination: .hotels)).isEmpty)
    var cities = state()
    cities.stops = ["Porto", "Lisbon"].enumerated().map { StopResult(index: $0, cityName: $1, sessionId: "s\($0)", dayNumbers: [$0 + 1]) }
    #expect(ResultsDay.key(cities).isEmpty)
    var comparison = state()
    comparison.comparisonVerdict = "Book the first one."
    #expect(ResultsDay.key(comparison).isEmpty)
    #expect(ResultsDay.key(nil).isEmpty)
  }

  @Test func someoneTypingOrReadingAMessageIsLeftOnTheAnswer() async {
    let rig = rig()
    await rig.day.load(state()) { true }
    #expect(rig.day.screen(state()) == .overview)
    await rig.day.show(.day)
    #expect(rig.day.screen(state()) == .day)
  }

  @Test func aTripWithNoStopsOpensOnTheAnswer() async {
    let rig = rig(Fixtures.trip(stops: []))
    await rig.day.load(state()) { false }
    #expect(rig.day.screen(state()) == .overview)
  }

  @Test func aFollowUpThatChangedTheTripShowsOnTheSideTheTravellerWasOn() async {
    let rig = rig()
    await rig.day.load(state()) { false }
    await rig.day.show(.overview)
    await rig.server.editElsewhere { $0 = TripOrder.removing("b", from: $0) }
    await rig.day.load(state()) { false }
    #expect(rig.day.screen(state()) == .overview)
    #expect(rig.day.trip?.store?.stops.map(\.id) == ["a"])
  }

  @Test func anotherSearchIsThePageUntilItsOwnTripHasLoaded() async {
    let rig = rig()
    await rig.day.load(state()) { false }
    let next = state(tripID: "t2", session: "s2")
    #expect(rig.day.screen(next) == .page)
    await rig.day.load(next) { false }
    #expect(rig.day.screen(next) == .day)
    #expect(rig.day.trip?.tripID == "t2")
  }
}
