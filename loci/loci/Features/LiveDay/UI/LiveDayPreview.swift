import Connect
import CoreLocation
import LociConnectProto
import SwiftProtobuf
import SwiftUI

/// The live day on a simulator with no server: three days in Barcelona, a
/// trip service that lives in memory, and a phone that stands where it is
/// told. Directions are Apple's own, so the streets are real when the
/// simulator has a network.
///
/// `-designPreview liveDay`, and optionally `-liveDayVariant <name>`.
struct LiveDayPreview: View {
  enum Variant: String {
    /// Day 1 at the middle height, the phone a few streets from the next stop.
    case standard
    case low, high
    case car, bike, transit
    case startPicker
    /// One stop picked: its pin grown, its row tinted.
    case selected
    /// Someone else's trip.
    case readOnly
    case allDone
    /// No network: estimates, dashed lines, ticks kept, no handles.
    case offline
    case noStops, noPositions
    /// Asked for "my location" from Lisbon.
    case farAway
    /// Asked for "my location" with location turned off.
    case denied
    /// Location never asked for: the From row offers it.
    case notAsked
    /// A trip that opens on Overview: its first day is a travel day.
    case overview
    /// La Boqueria locked in its place.
    case locked
    /// Best order asked for: the saving shown, nothing changed yet.
    case bestOrder
    /// A point held on the map, waiting for its name.
    case dropPin
    /// "Food & sights" on: the search's other places around the day.
    case places
    /// One of them picked: a restaurant, and the hotel.
    case placePicked, hotelPicked
    /// "Pick up where you left off": stops done, open and skipped, in Barcelona and Girona.
    case leftovers
    /// Every place of the leftovers trip seen on another trip: "Mark them seen" would finish it.
    case seenBefore
    /// App Store screenshots: a day with every stop placed, and a trip to pick up again on its Overview.
    case storeDay, storePickUp

    static var requested: Variant {
      let arguments = ProcessInfo.processInfo.arguments
      guard let index = arguments.firstIndex(of: "-liveDayVariant"), arguments.indices.contains(index + 1) else { return .standard }
      return Variant(rawValue: arguments[index + 1]) ?? .standard
    }
  }

  let variant: Variant

  /// A finished itinerary with a trip behind it: the Day, and the answer as
  /// its Overview. `-designPreview resultsLiveDay`.
  static var results: some View {
    let trip = Loci_Trip_TripDraft.previewBarcelona
    return ResultsLiveDayPreview(trip: trip, day: ResultsDay(environment: environment(for: .standard, trip: trip)))
  }

  @State private var path = ["trip"]
  private let environment: LiveDayEnvironment
  private let trip: Loci_Trip_TripDraft

  init(variant: Variant = .requested) {
    self.variant = variant
    let trip = Self.trip(for: variant)
    self.trip = trip
    environment = Self.environment(for: variant, trip: trip)
  }

  var body: some View {
    // Inside tabs and behind a back button, as the app shows it.
    TabView {
      Tab("Trips", systemImage: "suitcase") {
        NavigationStack(path: $path) {
          Color.lociPaper.ignoresSafeArea().navigationTitle("Trips")
            .navigationDestination(for: String.self) { _ in
              TripScreen(
                tripID: trip.id,
                opensOn: variant == .noStops ? .day : variant == .storePickUp ? .overview : nil,
                dayID: variant == .noStops ? "bcn-day-1" : nil,
                environment: environment,
                initial: initial
              )
            }
        }
      }
      Tab("Discover", systemImage: "sparkle.magnifyingglass") { Color.lociPaper.ignoresSafeArea() }
      Tab("Saved", systemImage: "bookmark") { Color.lociPaper.ignoresSafeArea() }
    }
    .tint(Color.lociPrimary)
    .actionToastHost()
    // `-liveDayDark`: dark without touching the simulator's own setting.
    .preferredColorScheme(ProcessInfo.processInfo.arguments.contains("-liveDayDark") ? .dark : nil)
  }

  private var initial: LiveDayView.Initial {
    var initial =
      switch variant {
      case .low: LiveDayView.Initial(detent: .low)
      case .high, .allDone, .readOnly, .offline, .locked: LiveDayView.Initial(detent: .high)
      case .bestOrder: LiveDayView.Initial(detent: .high, asksBestOrder: true)
      case .dropPin: LiveDayView.Initial(heldPoint: LiveDayView.HeldPoint(latitude: 41.3870, longitude: 2.1700))
      case .startPicker: LiveDayView.Initial(showsStartPicker: true)
      case .places: LiveDayView.Initial(showsPlaces: true)
      case .placePicked: LiveDayView.Initial(selectedID: "place:bcn-place-cerveseria", showsPlaces: true)
      case .hotelPicked: LiveDayView.Initial(selectedID: "place:bcn-place-casa-bonay", showsPlaces: true)
      case .selected: LiveDayView.Initial(selectedID: "bcn-1-0")
      default: LiveDayView.Initial()
      }
    initial.bareMap = ProcessInfo.processInfo.arguments.contains("-liveDayBareMap")
    return initial
  }

  // MARK: The phone and the server

  /// Passeig de Sant Joan, about a kilometre from the Sagrada Família.
  static let nearby = LocationFix.at(latitude: 41.3962, longitude: 2.1748)
  static let lisbon = LocationFix.at(latitude: 38.7139, longitude: -9.1394)

  static func environment(for variant: Variant, trip: Loci_Trip_TripDraft) -> LiveDayEnvironment {
    let suite = "loci-live-day-preview"
    UserDefaults.standard.removePersistentDomain(forName: suite)
    let defaults = UserDefaults(suiteName: suite) ?? .standard
    let preferences = OriginStore(defaults: defaults)
    let server = PreviewTripServer(trip)
    let isOffline = variant == .offline

    var preference = LiveDayPreference()
    switch variant {
    case .car: preference.mode = .car
    case .bike: preference.mode = .bike
    case .transit: preference.mode = .transit
    case .farAway, .denied: preference.origin = .myLocation
    default: break
    }
    preferences.save(preference, tripID: trip.id, dayID: "bcn-day-1")

    let location: LiveDayLocationClient =
      switch variant {
      case .farAway: .fixed(lisbon)
      case .denied: .fixed(.denied, access: .denied)
      case .notAsked: .fixed(.denied, access: .undetermined)
      default: .fixed(nearby)
      }

    var environment = LiveDayEnvironment(
      loadTrip: { _ in await server.trip },
      client: isOffline ? previewOfflineClient : server.client,
      marks: StopMarkClient { mark throws(TripRPCError) in
        if isOffline { throw TripRPCError(code: .unavailable, message: "offline") }
        try? await Task.sleep(for: .milliseconds(250))
        // Kept on the trip, as the server does: the trip read after the first
        // tick (`TripScreenModel.readDraftBack`) must still carry it.
        await server.mark(mark)
        var response = Loci_Gamification_MarkStopResponse()
        response.status = mark.status.proto
        response.pointsAwarded = mark.status == .done ? 10 : 0
        response.weekScore = Int64(mark.markedAt.timeIntervalSince1970)
        return response
      },
      cache: cache(isOffline: isOffline),
      preferences: preferences,
      outbox: StopMarkOutbox(defaults: defaults),
      ledger: StopVisitLedger(defaults: defaults),
      orders: previewOrders,
      capability: {
        let capability = StopOrderCapability()
        capability.set(isOffline ? .unknown : .new)
        return capability
      }(),
      places: previewPlaces,
      accountID: { "preview" },
      location: location,
      tripCache: nil,
      isOffline: isOffline,
      overviewTrip: trip,
      refreshLists: {}
    )
    if variant == .leftovers || variant == .seenBefore || variant == .storePickUp {
      environment.tripProgress = { true }
      environment.progress = variant == .seenBefore ? previewSeenBefore(trip.days.flatMap(\.stops).map(\.id)) : previewProgress
      environment.leftoverFix = { CLLocationCoordinate2D(latitude: 41.3962, longitude: 2.1748) }
    }
    return environment
  }

  /// `-liveDayFakeRoutes`: legs worked out on the phone, the same every run,
  /// so a UI test needs no network and never meets Apple's throttle.
  private static func cache(isOffline: Bool) -> RouteLegCache {
    if isOffline { return RouteLegCache(directions: { _, _, _ throws(DirectionsError) in throw .failed }) }
    guard ProcessInfo.processInfo.arguments.contains("-liveDayFakeRoutes") else { return .shared }
    return RouteLegCache(
      directions: { from, to, mode throws(DirectionsError) in
        let meters = CLLocation(latitude: from.latitude, longitude: from.longitude)
          .distance(from: CLLocation(latitude: to.latitude, longitude: to.longitude)) * 1.3
        let speed: Double =
          switch mode {
          case .walk: 1.3
          case .bike: 4.5
          case .car: 7
          case .transit: 5
          }
        // An elbow, as a street corner would make.
        let corner = CLLocationCoordinate2D(latitude: from.latitude, longitude: to.longitude)
        return RouteLeg(coordinates: mode == .transit ? [] : [from, corner, to], meters: meters, seconds: meters / speed)
      },
      pacing: RouteLegCache.Pacing(limit: 10_000)
    )
  }

  /// Day 1 with no stop the server could not place.
  private static func placeEveryStop(in trip: inout Loci_Trip_TripDraft) {
    trip.days[0].stops[3].check.status = .checked
    trip.days[0].stops[4].name = "El Xampanyet"
    trip.days[0].stops[4].latitude = 41.3846
    trip.days[0].stops[4].longitude = 2.1816
    trip.days[0].stops[4].check.status = .checked
  }

  private static func trip(for variant: Variant) -> Loci_Trip_TripDraft {
    var trip = Loci_Trip_TripDraft.previewBarcelona
    switch variant {
    case .readOnly:
      trip.owner.id = "someone-else"
      trip.viewerRole = .viewer
    case .allDone:
      for index in trip.days[0].stops.indices {
        trip.days[0].stops[index].status = index == 3 ? .skipped : .done
      }
    case .noStops:
      trip.days[0].stops = []
    case .noPositions:
      for index in trip.days[0].stops.indices {
        trip.days[0].stops[index].clearLatitude()
        trip.days[0].stops[index].clearLongitude()
      }
    case .locked:
      trip.days[0].stops[2].locked = true
    case .overview:
      trip.days[0].stops = []
      trip.days[0].travelDay = true
      if let today = DayTimeline.utcMidnight(ofDayContaining: Date()) { trip.days[0].date = .init(date: today) }
    case .storeDay:
      placeEveryStop(in: &trip)
    case .storePickUp:
      placeEveryStop(in: &trip)
      trip.savedAt = .init(date: Date())
      for index in 0...2 {
        trip.days[0].stops[index].status = .done
        trip.days[0].stops[index].statusAt = .init(date: Date(timeIntervalSinceNow: -20 * 86_400))
      }
      trip.days[0].stops[3].status = .skipped
    case .leftovers, .seenBefore:
      trip.savedAt = .init(date: Date())
      trip.days[0].stops[0].status = .done
      for index in 0...1 { trip.days[0].stops[index].statusAt = .init(date: Date(timeIntervalSinceNow: -20 * 86_400)) }
      trip.days[0].stops[2].status = .skipped
      trip.days[2].cityName = "Girona"
      let girona = [("Cathedral of Girona", 41.9876, 2.8258), ("Banys Àrabs", 41.9874, 2.8246), ("Cases de l'Onyar", 41.9850, 2.8240)]
      for (index, place) in girona.enumerated() {
        trip.days[2].stops[index].name = place.0
        trip.days[2].stops[index].latitude = place.1
        trip.days[2].stops[index].longitude = place.2
      }
      trip.days[2].stops[2].status = .skipped
    default:
      break
    }
    return trip
  }
}

private struct ResultsLiveDayPreview: View {
  let trip: Loci_Trip_TripDraft
  let day: ResultsDay

  @State private var path = ["answer"]

  var body: some View {
    NavigationStack(path: $path) {
      Color.lociPaper.ignoresSafeArea().navigationTitle("Discover")
        .navigationDestination(for: String.self) { _ in
          SearchResultsView(
            link: SessionLink(destination: .itinerary, sessionId: "preview"),
            restored: SearchState.resultsSample.with {
              $0.sessionId = "preview"
              $0.savedTripID = trip.id
            },
            day: day
          )
        }
        .appRouteDestinations()
    }
  }
}

extension Loci_Trip_TripDraft {
  /// Three days in Barcelona. Day 1 has one stop done, one whose position
  /// the server could not check, and one with no position at all.
  static var previewBarcelona: Loci_Trip_TripDraft {
    func stop(
      _ id: String,
      _ name: String,
      _ position: (Double, Double)?,
      status: Loci_Trip_TripStopStatus = .open,
      check: Loci_Trip_StopCheckStatus? = .checked
    ) -> Loci_Trip_TripStop {
      var stop = Loci_Trip_TripStop()
      stop.id = id
      stop.name = name
      stop.status = status
      stop.durationMinutes = 90
      if let position {
        stop.latitude = position.0
        stop.longitude = position.1
        if let check { stop.check.status = check }
      }
      return stop
    }
    let days: [(city: String, stops: [Loci_Trip_TripStop])] = [
      (
        "",
        [
          stop("bcn-1-0", "Sagrada Família", (41.4036, 2.1744)),
          stop("bcn-1-1", "Casa Milà", (41.3953, 2.1619), status: .done),
          stop("bcn-1-2", "La Boqueria", (41.3817, 2.1716)),
          stop("bcn-1-3", "Park Güell", (41.4145, 2.1527), check: .notFound),
          stop("bcn-1-4", "Vermouth with Marta", nil),
        ]
      ),
      (
        "",
        [
          stop("bcn-2-0", "Museu Nacional d'Art de Catalunya", (41.3685, 2.1535)),
          stop("bcn-2-1", "Fundació Joan Miró", (41.3686, 2.1600)),
          stop("bcn-2-2", "Carrer de Blai", (41.3743, 2.1640)),
        ]
      ),
      (
        "",
        [
          stop("bcn-3-0", "Museu Picasso", (41.3852, 2.1809)),
          stop("bcn-3-1", "Parc de la Ciutadella", (41.3881, 2.1873)),
          stop("bcn-3-2", "Platja de la Barceloneta", (41.3784, 2.1925)),
        ]
      ),
    ]
    var trip = Loci_Trip_TripDraft()
    trip.id = "00000000-0000-4000-8000-0000000000bc"
    trip.title = "Three days in Barcelona"
    trip.cityName = "Barcelona"
    trip.sourceSessionID = "preview"
    trip.version = 4
    trip.viewerRole = .owner
    trip.days = days.enumerated().map { index, entry in
      var day = Loci_Trip_TripDay()
      day.id = "bcn-day-\(index + 1)"
      day.dayNumber = Int32(index + 1)
      day.cityName = entry.city
      day.stops = entry.stops.enumerated().map { order, stop in
        var stop = stop
        stop.orderIndex = Int32(order)
        return stop
      }
      return day
    }
    var stay = Loci_Trip_TripStay()
    stay.cityName = "Barcelona"
    stay.name = "Hotel Eixample"
    stay.latitude = 41.3893
    stay.longitude = 2.1666
    trip.stays = [stay]
    return trip
  }
}

/// A TripService in memory: it keeps the trip, checks versions as the real
/// one does, and answers after a short wait.
private actor PreviewTripServer {
  typealias Trip = Loci_Trip_TripDraft

  private(set) var trip: Trip
  private var added = 0

  init(_ trip: Trip) { self.trip = trip }

  nonisolated var client: TripEditClient {
    TripEditClient(
      trip: { _ throws(TripRPCError) in await self.trip },
      tripForSession: { _ throws(TripRPCError) in nil },
      reorder: { _, day, ids, version throws(TripRPCError) in
        try await self.save(version) { TripOrder.applying(order: ids, dayID: day, to: $0) }
      },
      move: { _, stop, day, index, version throws(TripRPCError) in
        try await self.save(version) { TripOrder.applyingMove(stopID: stop, toDayID: day, toIndex: index, to: $0) }
      },
      remove: { _, stop, version throws(TripRPCError) in
        try await self.save(version) { TripOrder.removing(stop, from: $0) }
      },
      add: { _, day, stop, after, version throws(TripRPCError) in
        let name = await self.nextID()
        return try await self.save(version) { trip in
          var stop = stop
          stop.id = name
          return TripOrder.adding(stop, dayID: day, afterStopID: after, to: trip)
        }
      },
      lock: { _, stop, locked, version throws(TripRPCError) in
        try await self.save(version) { TripOrder.settingLocked(locked, stopID: stop, in: $0) }
      }
    )
  }

  /// MarkStop's effect on the trip: the stop's status, when it was set, and
  /// the draft the server keeps on a first tick.
  func mark(_ mark: StopMark) {
    for day in trip.days.indices {
      guard let index = trip.days[day].stops.firstIndex(where: { $0.id == mark.stopID }) else { continue }
      trip.days[day].stops[index].status = mark.status.proto
      if mark.status == .open {
        trip.days[day].stops[index].clearStatusAt()
      } else {
        trip.days[day].stops[index].statusAt = .init(date: mark.markedAt)
      }
    }
    if !trip.hasSavedAt { trip.savedAt = .init(date: mark.markedAt) }
  }

  private func nextID() -> String {
    added += 1
    return "bcn-added-\(added)"
  }

  private func save(_ version: Int64, _ change: @Sendable (Trip) -> Trip) async throws(TripRPCError) -> Trip {
    try? await Task.sleep(for: .milliseconds(250))
    guard version == trip.version else { throw TripRPCError(code: .failedPrecondition, message: "version conflict") }
    trip = change(trip)
    trip.version += 1
    return trip
  }
}

/// Trip progress in memory: the trip earned two achievements, and there is nothing to mark.
private let previewProgress = TripProgressClient(
  get: { _ throws(TripRPCError) in
    var unfinished = Loci_Achievement_AchievementSummary()
    unfinished.title = "Unfinished Business"
    var trailhead = Loci_Achievement_AchievementSummary()
    trailhead.title = "Trailhead"
    trailhead.kind = .track
    trailhead.tier = .silver
    var response = Loci_Gamification_GetTripProgressResponse()
    response.earned = [unfinished, trailhead]
    return response
  },
  markSeen: { _, _ throws(TripRPCError) in Loci_Gamification_MarkSeenStopsResponse() },
  completeDay: { _, _ throws(TripRPCError) in Loci_Gamification_CompleteTripDayResponse() }
)

/// The owner has been to all of these before, and marking them finishes the trip.
private func previewSeenBefore(_ stopIDs: [String]) -> TripProgressClient {
  TripProgressClient(
    get: { _ throws(TripRPCError) in
      var response = Loci_Gamification_GetTripProgressResponse()
      response.seenBefore = stopIDs.map { id in
        var seen = Loci_Gamification_SeenStop()
        seen.stopID = id
        return seen
      }
      return response
    },
    markSeen: { _, ids throws(TripRPCError) in
      var response = Loci_Gamification_MarkSeenStopsResponse()
      response.markedStopIds = ids
      response.tripFinished = true
      return response
    },
    completeDay: { _, _ throws(TripRPCError) in Loci_Gamification_CompleteTripDayResponse() }
  )
}

/// SuggestStopOrder on the phone: every order of the stops free to move is
/// tried, in straight lines, as the server would. Days here are short.
private let previewOrders = StopOrderClient { request throws(TripRPCError) in
  guard request.points.count >= 2 else { throw TripRPCError(code: .invalidArgument, message: "two points at least") }
  try? await Task.sleep(for: .milliseconds(400))
  return PreviewStopOrder.answer(request)
}

nonisolated private enum PreviewStopOrder {
  static func answer(_ request: Loci_Trip_SuggestStopOrderRequest) -> Loci_Trip_SuggestStopOrderResponse {
    let points = request.points
    let free = points.indices.filter { points[$0].hasPosition && !points[$0].fixed }
    var best = points
    var bestLength = length(points, origin: request)
    for order in permutations(free.map { points[$0] }) {
      var candidate = points
      for (slot, point) in zip(free, order) { candidate[slot] = point }
      let candidateLength = length(candidate, origin: request)
      if candidateLength < bestLength - 25 {
        best = candidate
        bestLength = candidateLength
      }
    }
    var response = Loci_Trip_SuggestStopOrderResponse()
    response.orderedIds = best.map(\.id)
    response.beforeMeters = length(points, origin: request)
    response.afterMeters = bestLength
    return response
  }

  private static func length(_ points: [Loci_Trip_RoutePoint], origin request: Loci_Trip_SuggestStopOrderRequest) -> Double {
    var path = points.filter(\.hasPosition).map { CLLocationCoordinate2D(latitude: $0.position.latitude, longitude: $0.position.longitude) }
    if request.hasOrigin { path.insert(CLLocationCoordinate2D(latitude: request.origin.latitude, longitude: request.origin.longitude), at: 0) }
    return zip(path, path.dropFirst()).reduce(0) { $0 + RouteEstimate.haversine($1.0, $1.1) }
  }

  private static func permutations<T>(_ items: [T]) -> [[T]] {
    guard items.count > 1, items.count <= 6 else { return [items] }
    return items.indices.flatMap { index in
      var rest = items
      let first = rest.remove(at: index)
      return permutations(rest).map { [first] + $0 }
    }
  }
}

/// What the trip's search found besides its plan, in the Eixample mostly, and
/// one place in Sitges, too far from any day to be drawn.
private let previewPlaces = DayPlacesLoader { _ in
  func place(_ id: String, _ name: String, _ latitude: Double, _ longitude: Double) -> Loci_Poi_POIDetailedInfo {
    var place = Loci_Poi_POIDetailedInfo()
    place.id = "bcn-place-\(id)"
    place.name = name
    place.latitude = latitude
    place.longitude = longitude
    return place
  }
  try? await Task.sleep(for: .milliseconds(300))
  var answer = Loci_Chat_AiCityResponse()
  answer.restaurants = [
    place("cerveseria", "Cerveseria Catalana", 41.3917, 2.1609),
    place("cal-pep", "Cal Pep", 41.3838, 2.1835),
    place("sitges", "El Pou", 41.2353, 1.8115),
  ]
  answer.itineraryResponse.bars = [place("paradiso", "Paradiso", 41.3838, 2.1823)]
  answer.hotels = [place("casa-bonay", "Casa Bonay", 41.3925, 2.1752)]
  answer.activities = [place("batllo", "Casa Batlló", 41.3917, 2.1649), place("sant-pau", "Recinte Modernista de Sant Pau", 41.4116, 2.1743)]
  // The plan's own stop comes back with the search; the day already has it.
  answer.pointsOfInterest = [place("sagrada", "Sagrada Família", 41.4036, 2.1744), place("catedral", "Catedral de Barcelona", 41.3840, 2.1762)]
  return answer
}

/// A server nobody can reach.
private let previewOfflineClient: TripEditClient = {
  let down = TripRPCError(code: .unavailable, message: "offline")
  return TripEditClient(
    trip: { _ throws(TripRPCError) in throw down },
    tripForSession: { _ throws(TripRPCError) in throw down },
    reorder: { _, _, _, _ throws(TripRPCError) in throw down },
    move: { _, _, _, _, _ throws(TripRPCError) in throw down },
    remove: { _, _, _ throws(TripRPCError) in throw down },
    add: { _, _, _, _, _ throws(TripRPCError) in throw down }
  )
}()
