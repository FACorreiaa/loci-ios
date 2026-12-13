import CoreLocation
import Foundation
import LociConnectProto
import Testing

@testable import loci

/// The search's other places: what counts as one, and which are drawn.
struct DayPlacesTests {
  private typealias Fixtures = LiveDayFixtures

  static func place(_ name: String, id: String = "", north: Double? = 0) -> Loci_Poi_POIDetailedInfo {
    var place = Loci_Poi_POIDetailedInfo()
    place.id = id
    place.name = name
    if let north {
      place.latitude = LiveDayFixtures.baixa.latitude + north / 100
      place.longitude = LiveDayFixtures.baixa.longitude
    }
    return place
  }

  private func dayPlace(_ name: String, north: Double) throws -> DayPlace {
    try #require(DayPlace(Self.place(name, north: north), kind: .sight))
  }

  @Test func everyListOfTheAnswerGivesItsKind() {
    var answer = Loci_Chat_AiCityResponse()
    answer.restaurants = [Self.place("Ramiro", id: "r1")]
    answer.itineraryResponse.restaurants = [Self.place("Zé da Mouraria")]
    answer.itineraryResponse.bars = [Self.place("Pavilhão Chinês")]
    answer.itineraryResponse.pointsOfInterest = [Self.place("The plan's own stop")]
    answer.hotels = [Self.place("Hotel Mundial")]
    answer.activities = [Self.place("Fado in Chiado")]
    answer.pointsOfInterest = [Self.place("Castelo")]

    let found = DayPlaces.found(in: answer)

    #expect(found.map(\.name) == ["Ramiro", "Zé da Mouraria", "Pavilhão Chinês", "Hotel Mundial", "Fado in Chiado", "Castelo"])
    #expect(found.map(\.kind) == [.food, .food, .food, .hotel, .sight, .sight])
    #expect(found.first?.id == "r1")
    #expect(found.first?.pinID == "place:r1")
  }

  @Test func aPlaceComesOnceAndNeedsANameAndAPosition() {
    var answer = Loci_Chat_AiCityResponse()
    answer.restaurants = [Self.place("Café  Janis"), Self.place("  "), Self.place("Nowhere", north: nil)]
    answer.activities = [Self.place("cafe janis"), Self.place("Same id", id: "x"), Self.place("Other name", id: "x")]
    #expect(DayPlaces.found(in: answer).map(\.name) == ["Café  Janis", "Same id"])
  }

  @Test func onlyPlacesNearTheDayAndNotOnTheTripAreDrawnNearestFirst() throws {
    // A hundredth of a degree north is 1.1 km.
    let places = try [dayPlace("Far", north: 5), dayPlace("Two", north: 2), dayPlace("One", north: 1), dayPlace("Planned", north: 0.5)]
    let near = DayPlaces.near([Fixtures.baixa], among: places, onTrip: [DayPlace.key("planned")])
    #expect(near.map(\.name) == ["One", "Two"])
    #expect(DayPlaces.near([], among: places, onTrip: []).isEmpty)
  }

  @Test func aFewDozenAtMost() throws {
    let places = try (0..<60).map { try dayPlace("Place \($0)", north: Double($0) / 100) }
    let near = DayPlaces.near([Fixtures.baixa], among: places, onTrip: [])
    #expect(near.count == DayPlaces.limit)
    #expect(near.first?.name == "Place 0")
  }

  // MARK: Reading the searches

  private func trip(source: String, cities: [String] = []) -> Loci_Trip_TripDraft {
    var trip = Fixtures.trip(stops: ["a"])
    trip.sourceSessionID = source
    trip.cities = cities.map { id in
      var city = Loci_Trip_TripCity()
      city.sessionID = id
      return city
    }
    return trip
  }

  @Test func eachSearchOfTheTripIsReadOnce() async throws {
    let trip = trip(source: "s1", cities: ["s1", "s2", ""])
    #expect(DayPlacesLoader.sessions(of: trip) == ["s1", "s2"])
    #expect(DayPlacesLoader.sessions(of: self.trip(source: "")).isEmpty)
    let loader = DayPlacesLoader { id in
      var answer = Loci_Chat_AiCityResponse()
      answer.restaurants = [Self.place("Everywhere"), Self.place("Only \(id)")]
      return answer
    }
    #expect(try await loader.places(for: trip).map(\.name) == ["Everywhere", "Only s1", "Only s2"])
  }

  @Test func oneSearchMissingLeavesTheOthersAndAllMissingIsSaid() async throws {
    let trip = trip(source: "s1", cities: ["s1", "s2"])
    let half = DayPlacesLoader { id in
      guard id == "s2" else { return nil }
      var answer = Loci_Chat_AiCityResponse()
      answer.restaurants = [Self.place("Ramiro")]
      return answer
    }
    #expect(try await half.places(for: trip).map(\.name) == ["Ramiro"])
    await #expect(throws: DayPlacesLoader.Unavailable.self) { try await DayPlacesLoader { _ in nil }.places(for: trip) }
  }
}

/// "Food & sights" on the day: the toggle, adding a place, starting at a hotel.
@MainActor @Suite(.serialized) struct LiveDayPlacesTests {
  private typealias Fixtures = LiveDayFixtures
  private typealias Support = LiveDayTestSupport

  /// What the search answers, changed by a test between two reads.
  private actor FakeSearch {
    private(set) var reads = 0
    private var answer: Loci_Chat_AiCityResponse?

    init(_ answer: Loci_Chat_AiCityResponse?) { self.answer = answer }

    func set(_ answer: Loci_Chat_AiCityResponse?) { self.answer = answer }

    func read() -> Loci_Chat_AiCityResponse? {
      reads += 1
      return answer
    }
  }

  private struct Rig {
    let store: LiveDayStore
    let server: FakeTripServer
    let search: FakeSearch
  }

  private func rig(_ trip: Loci_Trip_TripDraft, answer: Loci_Chat_AiCityResponse?) -> Rig {
    let suite = UserDefaults(suiteName: "live-day-places-\(UUID().uuidString)") ?? .standard
    let server = FakeTripServer(trip)
    let search = FakeSearch(answer)
    let directions = FakeDirections()
    let clock = FakeClock()
    let capability = StopOrderCapability()
    capability.set(.new)
    let store = LiveDayStore(
      trip: trip,
      dayID: "d1",
      client: server.client,
      marks: FakeMarks().client,
      cache: RouteLegCache(directions: directions.closure, pacing: .init(limit: 10_000), now: { clock.now() }, sleep: { clock.sleep($0) }),
      preferences: OriginStore(defaults: suite),
      outbox: StopMarkOutbox(defaults: suite),
      ledger: StopVisitLedger(defaults: suite),
      capability: capability,
      places: DayPlacesLoader { _ in await search.read() },
      accountID: { "me" },
      delay: { _ in },
      pause: ManualDelay().closure,
      now: { clock.now() }
    )
    store.updateLocation(.denied)
    return Rig(store: store, server: server, search: search)
  }

  /// a, b, c, each 1.1 km north of the last, and a day in another place.
  private func trip() -> Loci_Trip_TripDraft {
    var trip = Fixtures.trip([
      Fixtures.day("d1", [Fixtures.stop("a", north: 0), Fixtures.stop("b", north: 1), Fixtures.stop("c", north: 2)]),
      Fixtures.day("d2", [Fixtures.stop("tomorrow", north: 1)], number: 2),
    ])
    trip.sourceSessionID = "s1"
    trip.stays = [Fixtures.stay(city: "Lisbon", north: 0.2)]
    return trip
  }

  private var answer: Loci_Chat_AiCityResponse {
    var answer = Loci_Chat_AiCityResponse()
    answer.restaurants = [DayPlacesTests.place("Ramiro", id: "r1", north: 1.5)]
    answer.hotels = [DayPlacesTests.place("Hotel Mundial", id: "h1", north: 0.4), DayPlacesTests.place("Hotel Lisbon", north: 0.2)]
    answer.pointsOfInterest = [DayPlacesTests.place("B", north: 1), DayPlacesTests.place("Tomorrow", north: 1)]
    return answer
  }

  private func shown(_ name: String, in store: LiveDayStore) throws -> DayPlace {
    try #require(store.shownPlaces.first { $0.name == name })
  }

  @Test func turningItOnReadsTheSearchOnceAndLeavesOutWhatTheTripHas() async {
    let rig = rig(trip(), answer: answer)
    #expect(rig.store.offersPlaces)
    #expect(rig.store.shownPlaces.isEmpty)

    await rig.store.togglePlaces()
    // Not stop B, nor tomorrow's stop, nor the hotel already on the map.
    #expect(Set(rig.store.shownPlaces.map(\.name)) == ["Ramiro", "Hotel Mundial"])
    #expect(rig.store.notice == nil)

    await rig.store.togglePlaces()
    #expect(rig.store.shownPlaces.isEmpty)
    await rig.store.togglePlaces()
    #expect(rig.store.shownPlaces.count == 2)
    #expect(await rig.search.reads == 1)
  }

  @Test func aTripWithNoSearchBehindItOffersNothing() {
    var trip = trip()
    trip.clearSourceSessionID()
    #expect(!rig(trip, answer: answer).store.offersPlaces)
  }

  @Test func aFailedReadTurnsItOffAndSaysSo() async {
    let rig = rig(trip(), answer: nil)
    await rig.store.togglePlaces()
    #expect(!rig.store.places.isOn)
    #expect(!rig.store.places.isLoading)
    #expect(rig.store.notice == LiveDayStore.placesFailedNotice)
  }

  @Test func anEmptyAnswerIsSaidAndAskedAgain() async {
    let rig = rig(trip(), answer: Loci_Chat_AiCityResponse())
    await rig.store.togglePlaces()
    #expect(rig.store.places.isOn)
    #expect(rig.store.notice == LiveDayStore.noPlacesNotice)

    await rig.search.set(answer)
    await rig.store.togglePlaces()
    await rig.store.togglePlaces()
    #expect(rig.store.shownPlaces.count == 2)
  }

  @Test func addingPutsItWhereItCostsLeastAndTakesItsPinAway() async throws {
    let rig = rig(trip(), answer: answer)
    await rig.store.togglePlaces()
    let ramiro = try shown("Ramiro", in: rig.store)
    #expect(rig.store.insertion(of: ramiro)?.afterName == "B")
    #expect(rig.store.place(pin: ramiro.pinID) == ramiro)
    #expect(rig.store.place(pin: "b") == nil)

    #expect(rig.store.add(ramiro) == "Ramiro added to the day, after B.")

    #expect(rig.store.stops.map(\.name) == ["A", "B", "Ramiro", "C"])
    #expect(rig.store.place(pin: ramiro.pinID) == nil)
    #expect(await Support.eventually { await rig.server.saveCalls == ["add:Ramiro()->d1@b:v1"] })
    let saved = await rig.server.trip.days[0].stops.first { $0.name == "Ramiro" }
    #expect(saved?.hasLatitude == true)
  }

  /// A stop done on this phone, before the trip says so, is no place to go after.
  @Test func aDoneStopIsNeverWhatItFollows() async throws {
    let rig = rig(trip(), answer: answer)
    await rig.store.togglePlaces()
    await rig.store.mark(stopID: "b", .done)
    #expect(try rig.store.insertion(of: shown("Ramiro", in: rig.store))?.afterStopID != "b")
  }

  /// A second place, added while the first is on its way, does not follow it:
  /// the server has not named it yet.
  @Test func aStopOnItsWayIsNeverWhatItFollows() async throws {
    var answer = answer
    answer.restaurants.append(DayPlacesTests.place("Next door", north: 1.51))
    let rig = rig(trip(), answer: answer)
    await rig.server.saves.hold()
    await rig.store.togglePlaces()
    _ = try rig.store.add(shown("Ramiro", in: rig.store))
    #expect(try rig.store.insertion(of: shown("Next door", in: rig.store))?.afterStopID == "b")
    await rig.server.saves.open()
  }

  @Test func offlineNothingIsAdded() async throws {
    let rig = rig(trip(), answer: answer)
    await rig.store.togglePlaces()
    rig.store.setOffline(true)
    #expect(try rig.store.add(shown("Ramiro", in: rig.store)) == nil)
    #expect(rig.store.stops.count == 3)
  }

  @Test func theDayStartsAtAHotelWhichThenHasOnePin() async throws {
    let rig = rig(trip(), answer: answer)
    await rig.store.togglePlaces()
    let hotel = try shown("Hotel Mundial", in: rig.store)

    #expect(rig.store.startAt(hotel) == rig.store.chosenOrigin)

    #expect(rig.store.origin?.name == "Hotel Mundial")
    #expect(rig.store.shownPlaces.map(\.name) == ["Ramiro"])
  }
}
