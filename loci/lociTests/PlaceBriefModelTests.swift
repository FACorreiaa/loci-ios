import CoreLocation
import Foundation
import LociConnectProto
import SwiftProtobuf
import Testing

@testable import loci

@MainActor struct PlaceBriefModelTests {
  /// What the fake server and location saw, shared with the `@Sendable` closures.
  private final class Probe: @unchecked Sendable {
    private let lock = NSLock()
    private var _requests: [Loci_Localcontext_GetPlaceBriefRequest] = []
    private var _prompted = false
    private var _profileAsked = false

    var requests: [Loci_Localcontext_GetPlaceBriefRequest] { lock.withLock { _requests } }
    var prompted: Bool { lock.withLock { _prompted } }
    var profileAsked: Bool { lock.withLock { _profileAsked } }

    func record(_ request: Loci_Localcontext_GetPlaceBriefRequest) { lock.withLock { _requests.append(request) } }
    func prompt() { lock.withLock { _prompted = true } }
    func askProfile() { lock.withLock { _profileAsked = true } }
  }

  private static func brief(_ name: String, id: String = "") -> Loci_Localcontext_PlaceBrief {
    var brief = Loci_Localcontext_PlaceBrief()
    brief.city.name = name
    brief.city.id = id
    brief.city.timeZone = "Europe/Lisbon"
    return brief
  }

  private static func cache() -> LocalCache {
    LocalCache(root: FileManager.default.temporaryDirectory.appending(path: "loci-place-\(UUID().uuidString)"))
  }

  private static let lisbonID = "3f2b8c1e-9a4d-4e6f-8b1a-2c3d4e5f6a7b"

  private func model(
    authorized: Bool = false,
    fix: CLLocationCoordinate2D? = nil,
    profile: (String, String)? = nil,
    answer: PlaceCall<Loci_Localcontext_PlaceBrief> = .ok(brief("Lisbon", id: lisbonID)),
    highlights: PlaceCall<[Loci_Localcontext_PlaceHighlight]> = .ok([]),
    cache: LocalCache = cache(),
    probe: Probe
  ) -> PlaceBriefModel {
    PlaceBriefModel(
      dependencies: .init(
        isAuthorized: { authorized },
        locate: { authorized ? fix : nil },
        requestLocation: {
          probe.prompt()
          return fix
        },
        profile: {
          probe.askProfile()
          return profile.map { (city: $0.0, country: $0.1) }
        },
        brief: { request in
          probe.record(request)
          return answer
        },
        highlights: { _ in highlights },
        cache: cache
      )
    )
  }

  private static func trip(city: String, cityID: String? = nil, dayCity: String = "") -> Loci_Trip_TripDraft {
    var trip = Loci_Trip_TripDraft()
    trip.id = "t1"
    trip.cityName = city
    if let cityID { trip.cityID = cityID }
    var day = Loci_Trip_TripDay()
    day.cityName = dayCity
    trip.days = [day]
    return trip
  }

  @Test func neverPromptsOnLoad() async {
    let probe = Probe()
    let place = model(authorized: false, fix: CLLocationCoordinate2D(latitude: 38.72, longitude: -9.14), probe: probe)
    await place.load(today: nil, continueTrip: nil)
    #expect(!probe.prompted)
    // No location, trips or profile: the hero asks rather than guessing a city.
    #expect(place.needsPlace)
    #expect(probe.requests.isEmpty)
    #expect(!place.showsHero)
  }

  @Test func deviceComesFirstAndSendsNoCountry() async throws {
    let probe = Probe()
    let lisbon = CLLocationCoordinate2D(latitude: 38.7223, longitude: -9.1393)
    let place = model(authorized: true, fix: lisbon, profile: ("Porto", "PT"), probe: probe)
    let upcoming = ContinueTrip(trip: Self.trip(city: "Rome"), kind: .upcoming)
    await place.load(today: nil, continueTrip: upcoming)
    let request = try #require(probe.requests.first)
    #expect(request.where == .device(.with { $0.latitude = 38.72; $0.longitude = -9.14 }))
    #expect(!request.hasCountryCode)
    #expect(request.hasDeviceTimeZone)
    #expect(!probe.profileAsked)
    #expect(place.showsHero)
  }

  @Test func upcomingTripBeforeProfile() async throws {
    let probe = Probe()
    let place = model(profile: ("Porto", "PT"), probe: probe)
    let upcoming = ContinueTrip(trip: Self.trip(city: "Rome", cityID: Self.lisbonID, dayCity: "Rome"), kind: .upcoming)
    await place.load(today: nil, continueTrip: upcoming)
    // The day has no id; the name goes, never a stand-in.
    #expect(try #require(probe.requests.first).where == .cityName("Rome"))
    #expect(!probe.profileAsked)
  }

  @Test func aTripKeptFromThePastIsNotThePlace() async throws {
    let probe = Probe()
    let place = model(profile: ("Porto", "Portugal"), probe: probe)
    let past = ContinueTrip(trip: Self.trip(city: "Rome"), kind: .latestKept)
    await place.load(today: nil, continueTrip: past)
    let request = try #require(probe.requests.first)
    #expect(request.where == .cityName("Porto"))
    // "Portugal" is not a two-letter code: no country sent.
    #expect(!request.hasCountryCode)
  }

  @Test func tripIDOnlyWhenItIsAUUID() {
    #expect(PlaceSource.trip(cityID: Self.lisbonID, cityName: "Lisbon").request()?.where == .cityID(Self.lisbonID))
    let upcoming = ContinueTrip(trip: Self.trip(city: "Lisbon", cityID: "lisbon"), kind: .upcoming)
    let named = PlaceSource.pick(device: nil, today: nil, continueTrip: upcoming, profile: nil)
    #expect(named.request()?.where == .cityName("Lisbon"))
    #expect(PlaceSource.countryCode(" pt ") == "PT")
    #expect(PlaceSource.countryCode("Portugal") == nil)
  }

  @Test func aFailureWithNoCopyHidesTheHero() async {
    let probe = Probe()
    let place = model(profile: ("Porto", "PT"), answer: .failed, probe: probe)
    await place.load(today: nil, continueTrip: nil)
    #expect(!place.showsHero)
    #expect(!place.needsPlace)
  }

  @Test func paintsTheCopyThenKeepsItOffline() async throws {
    let cache = Self.cache()
    let probe = Probe()
    let online = model(profile: ("Porto", "PT"), answer: .ok(Self.brief("Porto")), cache: cache, probe: probe)
    await online.load(today: nil, continueTrip: nil)
    let offline = model(profile: ("Porto", "PT"), answer: .failed, cache: cache, probe: probe)
    await offline.load(today: nil, continueTrip: nil)
    #expect(offline.showsHero)
    #expect(offline.brief?.city.name == "Porto")
  }

  @Test func switchedOffDropsTheCopy() async throws {
    let cache = Self.cache()
    let probe = Probe()
    await model(profile: ("Porto", "PT"), answer: .ok(Self.brief("Porto")), cache: cache, probe: probe).load(today: nil, continueTrip: nil)
    let off = model(profile: ("Porto", "PT"), answer: .off, cache: cache, probe: probe)
    await off.load(today: nil, continueTrip: nil)
    #expect(off.isOff)
    #expect(!off.showsHero)
    let key = PlaceSource.profile(cityName: "Porto", countryCode: "PT").key
    #expect(await cache.get(Loci_Localcontext_PlaceBrief.self, kind: .placeBrief, id: key) == nil)
  }

  @Test func highlightsOnlyByResolvedCity() async {
    let probe = Probe()
    var sight = Loci_Localcontext_PlaceHighlight()
    sight.name = "Alfama"
    let withID = model(profile: ("Lisbon", "PT"), highlights: .ok([sight]), probe: probe)
    await withID.load(today: nil, continueTrip: nil)
    #expect(withID.highlights.count == 1)
    let noID = model(profile: ("Lisbon", "PT"), answer: .ok(Self.brief("Lisbon")), highlights: .ok([sight]), probe: probe)
    await noID.load(today: nil, continueTrip: nil)
    #expect(noID.highlights.isEmpty)
  }

  @Test func useMyLocationIsThePromptAndPicksTheDevice() async throws {
    let probe = Probe()
    let place = model(fix: CLLocationCoordinate2D(latitude: 41.15, longitude: -8.61), probe: probe)
    await place.locate(today: nil, continueTrip: nil)
    #expect(probe.prompted)
    #expect(place.source.isDevice)
    #expect(place.deviceFix != nil)
  }

  @Test func staleCurrentIsNotShownAsNow() async {
    let probe = Probe()
    var brief = Self.brief("Lisbon", id: Self.lisbonID)
    brief.current.tempC = 14
    brief.current.asOf = .init(date: Date().addingTimeInterval(-4 * 60 * 60))
    let place = model(profile: ("Lisbon", "PT"), answer: .ok(brief), probe: probe)
    await place.load(today: nil, continueTrip: nil)
    #expect(place.showsHero)
    #expect(place.current(at: Date()) == nil)
    #expect(place.current(at: Date().addingTimeInterval(-3.5 * 60 * 60))?.tempC == 14)
  }

  @Test func reloadsOnlyWhenTheTripTierMoves() async {
    let probe = Probe()
    let place = model(profile: ("Porto", "PT"), probe: probe)
    await place.load(today: nil, continueTrip: nil)
    #expect(probe.requests.count == 1)
    await place.reloadForTrips(today: nil, continueTrip: nil)
    #expect(probe.requests.count == 1)
    await place.reloadForTrips(today: nil, continueTrip: .init(trip: Self.trip(city: "Rome"), kind: .upcoming))
    #expect(probe.requests.count == 2)
    #expect(probe.requests.last?.where == .cityName("Rome"))
  }
}
