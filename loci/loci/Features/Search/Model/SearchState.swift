import Algorithms
import Foundation
import LociConnectProto

/// Everything one search has produced so far, built up event by event from
/// ChatService.StreamChat. Mirrors what web keeps in its live-stream store
/// (loci-client/src/lib/streaming/live-stream-store.ts).
nonisolated struct SearchState: Equatable, Sendable {
  enum Status: Equatable, Sendable {
    case idle
    case streaming
    /// The client lost the stream; the server may still be generating.
    case detached
    case completed
    case failed(String)
    /// ERROR arrived after places had already streamed: web keeps the results
    /// and shows the error on the status rail. Not a dead end.
    case completedWithError(String)
  }

  /// What the page shows, in web's `ItineraryStreamView` terms.
  enum Phase: Equatable, Sendable {
    /// Nothing to show yet: skeleton cards.
    case skeleton
    /// Places are in, more may come (photos, days).
    case enriching
    case done
  }

  var sessionId: String?
  var destination: SearchDestination = .itinerary
  /// The server's domain name for the route's `domain` query item (web sends the same).
  var domain: String?
  var cityName: String?
  var query = ""
  var status: Status = .idle

  /// Tokens, appended as they arrive, before any structured result.
  var text = ""
  var progressStage: String?
  var progressPercent: Int?

  var cityData: Loci_City_GeneralCityData?
  var itinerary: Loci_Chat_AiCityResponse?
  var generalPOIs: [Loci_Poi_POIDetailedInfo] = []
  var hotels: [Loci_Poi_POIDetailedInfo] = []
  var restaurants: [Loci_Poi_POIDetailedInfo] = []
  var activities: [Loci_Poi_POIDetailedInfo] = []
  /// The city's typical gastronomy: a section under itinerary and general
  /// results, and the whole answer of a gastronomy search ("food in Madeira").
  var gastronomy: Loci_Gastronomy_CityGastronomy?
  /// Changes the planner proposes to the search's trip (ChatRequest.trip_id), in arrival order.
  var proposals: [Loci_Chat_ActionProposal] = []
  /// Walking legs between a day's stops, keyed by plan day, for a traveller
  /// with access needs (ACCESSIBLE_ROUTE, sent after the itinerary).
  var accessibleRoutes: [Int: Loci_Chat_AccessibleRoutePayload] = [:]
  /// The answer to "which of these should I book?" for hotel links pasted
  /// into the chat (HOTEL_COMPARISON). Tokens are never shown, so on such a
  /// turn this card is the answer.
  var hotelReport: Loci_Chat_HotelComparisonReport?
  /// A hotel comparison's verdict, read back from its thread when this phone
  /// has no copy of the report because the comparison ran on another device.
  /// The server keeps the question and the verdict, not the card.
  var comparisonVerdict: String?

  /// The newest event id: the `resume_token` for a reattach.
  var lastEventId: String?
  /// `(event_id, payload case)` pairs already applied. The server reuses one
  /// event id for several events (chat_process_stream.go, recommendationRunID),
  /// so the id alone would drop real events.
  var seen: Set<String> = []

  /// The server's `planned_days`; 0 when unknown.
  var plannedDays = 0

  /// A multi-city search's route (chat.proto RoutePayload); nil for one city.
  var route: Loci_Chat_RoutePayload?
  /// Each city's own results, in route order. Empty for one city.
  var stops: [StopResult] = []
  var isMultiCity: Bool { stops.count >= 2 }
  /// COMPLETE said the result is not on the stream: fetch it with GetChatSession.
  var needsSessionFetch = false
  /// The trip the server saved this itinerary as, from COMPLETE's navigation
  /// (web: chatStream.ts tripIdFromNavigation). Drives "Trip saved · Edit trip".
  var savedTripID: String?

  var isActive: Bool { status == .streaming || status == .detached }

  /// The failure a user's Stop leaves behind. Not a snag, so the header stays quiet.
  static let stoppedMessage = "Stopped."

  var phase: Phase {
    if !hasResult { return .skeleton }
    return isActive ? .enriching : .done
  }

  /// The text of a failure, whether it ended the search or came after results.
  var failureMessage: String? {
    switch status {
    case .failed(let message), .completedWithError(let message): message
    default: nil
    }
  }

  /// Itinerary stops grouped by day (web `groupStopsByDay`); lists are one group.
  var dayGroups: [DayGroup] {
    switch destination {
    case .itinerary: DayGrouping.groups(places)
    default: places.isEmpty ? [] : [DayGroup(number: 1, stops: places)]
    }
  }

  /// Top-level places outside the itinerary: "More to explore".
  var extras: [Loci_Poi_POIDetailedInfo] {
    guard destination == .itinerary, let itinerary else { return [] }
    let planned = itinerary.itineraryResponse.pointsOfInterest
    guard !planned.isEmpty else { return [] }
    return DayGrouping.extras(all: itinerary.pointsOfInterest + generalPOIs, itinerary: planned)
  }

  var link: SessionLink? {
    sessionId.map { SessionLink(destination: destination, sessionId: $0, cityName: cityName, domain: domain) }
  }

  /// The places for this search's result page.
  var places: [Loci_Poi_POIDetailedInfo] {
    switch destination {
    case .hotels: hotels
    case .restaurants: restaurants
    case .activities: activities
    case .itinerary: itineraryPlaces
    }
  }

  private var itineraryPlaces: [Loci_Poi_POIDetailedInfo] {
    guard let itinerary else { return generalPOIs }
    if !itinerary.itineraryResponse.pointsOfInterest.isEmpty { return itinerary.itineraryResponse.pointsOfInterest }
    if !itinerary.pointsOfInterest.isEmpty { return itinerary.pointsOfInterest }
    return generalPOIs
  }

  /// Something to draw: places, an itinerary, the local food, or a hotel
  /// comparison (its report, or the verdict its thread kept). A turn that
  /// brought only a report is a finished answer.
  var hasResult: Bool { hasPlaceResult || hotelReport != nil || comparisonVerdict != nil }

  /// Places, an itinerary or the local food: what Save, Share and the status
  /// rail's counts are about. A hotel comparison is none of those.
  var hasPlaceResult: Bool { !places.isEmpty || itinerary != nil || gastronomy != nil }

  /// The proposal the server sent right after the report, whose options are
  /// the report's hotels in order. Nil when no trip of the traveller's has the
  /// city (or the proposal is not on this phone): the card then asks which trip.
  var stayProposal: Loci_Chat_ActionProposal? {
    hotelReport.flatMap { HotelReport.stayProposal(for: $0, in: proposals) }
  }

  /// A "food in Madeira" search: the answer is the gastronomy, not places.
  var isGastronomySearch: Bool { domain == "gastronomy" }

  /// Every place from every event, without repeats: what web's /nearme shows
  /// (general POIs, restaurants, hotels and activities together).
  var allPlaces: [Loci_Poi_POIDetailedInfo] {
    (itineraryPlaces + hotels + restaurants + activities).uniqued(on: \.stableID)
  }
}

/// One city of a multi-city search: the same state a single-city search
/// builds, per city.
nonisolated struct StopResult: Equatable, Sendable {
  var index: Int
  var cityName: String
  var sessionId: String
  /// Trip-wide day numbers spent here.
  var dayNumbers: [Int]
  var state = SearchState()
  /// Set when this city failed; the others go on.
  var error: String?
}

/// What applying an event asks the controller to do.
nonisolated enum SearchEffect: Equatable, Sendable {
  /// The server named the session: navigate to its result page (web: onStart → getDomainRoute).
  case started(SessionLink)
  case completed
  case failed(message: String, retryable: Bool)
}

nonisolated extension SearchState {
  /// Apply one stream event. Returns an effect for the start, the end and errors.
  @discardableResult mutating func apply(_ event: Loci_Chat_StreamEvent) -> SearchEffect? {
    guard let payload = event.payload else { return nil }
    if !event.eventID.isEmpty {
      let stop = event.hasStopIndex ? String(event.stopIndex) : "-"
      let key = "\(event.eventID)|\(payload.caseName)|\(stop)"
      guard seen.insert(key).inserted else { return nil }
      lastEventId = event.eventID
    }

    if applyMultiCity(event, payload) || applyGastronomy(payload) || applyTripAction(payload) || applyAccessibleRoute(payload)
      || applyHotelComparison(payload)
    {
      return nil
    }

    switch payload {
    case .start(let start):
      sessionId = start.sessionID
      domain = start.domain.routeName
      destination = SearchDestination(domain: start.domain.routeName)
      if start.hasCityName, !start.cityName.isEmpty { cityName = start.cityName }
      status = .streaming
      return link.map(SearchEffect.started)
    case .token(let token), .partial(let token):
      text += token.text
      // The newest signal wins: once words arrive the header says "is writing"
      // until the server names another stage.
      progressStage = nil
      progressPercent = nil
    case .progress(let progress):
      progressStage = progress.stage
      progressPercent = progress.hasPercent ? Int(progress.percent) : nil
    case .cityData(let data):
      absorb(city: data.hasGeneralCityData ? data.generalCityData : nil)
    case .itinerary(let payload):
      if payload.hasCityResponse {
        itinerary = payload.cityResponse
        absorb(city: payload.cityResponse.hasGeneralCityData ? payload.cityResponse.generalCityData : nil)
      }
    case .generalPois(let payload):
      generalPOIs = payload.pois
      absorb(city: payload.hasGeneralCityData ? payload.generalCityData : nil)
    case .hotels(let payload):
      hotels = payload.pois
      absorb(city: payload.hasGeneralCityData ? payload.generalCityData : nil)
    case .restaurants(let payload):
      restaurants = payload.pois
      absorb(city: payload.hasGeneralCityData ? payload.generalCityData : nil)
    case .activities(let payload):
      activities = payload.activities
      absorb(city: payload.hasGeneralCityData ? payload.generalCityData : nil)
    case .error(let error):
      let message = error.userMessage.isEmpty ? "The search failed." : error.userMessage
      status = hasResult ? .completedWithError(message) : .failed(message)
      return .failed(message: error.userMessage, retryable: error.retryable)
    case .complete(let complete):
      if !complete.sessionID.isEmpty { sessionId = complete.sessionID }
      failUnfinishedStops()
      if complete.hasResult, complete.result.hasContent, destination == .itinerary || itinerary == nil {
        adopt(complete.result)
      }
      needsSessionFetch = complete.loadFromSession && !hasResult
      savedTripID = Self.tripID(from: event) ?? savedTripID
      status = .completed
      return .completed
    case .route, .gastronomy, .actionProposal, .accessibleRoute, .hotelComparison, .tripEdit, .tripPick:
      // Route, gastronomy, trip actions, walking legs and hotel reports are
      // handled above. Trip edits and picks are the trip turn's
      // (`SearchSessionController.tripTurn`), not the search state's.
      break
    }
    return nil
  }

  /// web: tripIdFromNavigation. `queryParams.tripId` first, else the id in a
  /// `/trips/:id` URL. CompletePayload itself has no trip id; the server puts
  /// it on the event's navigation when it auto-saved the itinerary.
  static func tripID(from event: Loci_Chat_StreamEvent) -> String? {
    event.hasNavigation ? tripID(from: event.navigation) : nil
  }

  static func tripID(from navigation: Loci_Chat_NavigationData) -> String? {
    if let query = navigation.queryParams["tripId"]?.trimmingCharacters(in: .whitespaces), !query.isEmpty { return query }
    guard let range = navigation.url.range(of: "/trips/") else { return nil }
    let id = navigation.url[range.upperBound...].prefix { !"/?#".contains($0) }
    return id.isEmpty ? nil : String(id)
  }

  /// Take a full AiCityResponse, from the stream, the phone's copy or GetChatSession.
  mutating func adopt(_ result: Loci_Chat_AiCityResponse) {
    itinerary = result
    if result.hasItineraryResponse { plannedDays = Int(result.itineraryResponse.plannedDays) }
    if !result.hotels.isEmpty { hotels = result.hotels }
    if !result.restaurants.isEmpty { restaurants = result.restaurants }
    if !result.activities.isEmpty { activities = result.activities }
    if result.hasGastronomy, !result.gastronomy.dishes.isEmpty { gastronomy = result.gastronomy }
    absorb(city: result.hasGeneralCityData ? result.generalCityData : nil)
  }

  /// The gastronomy section, sent as soon as it is ready, before the itinerary
  /// that carries it again. Its own function so `apply` stays one switch.
  /// A trip-action proposal: kept once, however many times a resumed stream replays it.
  private mutating func applyTripAction(_ payload: Loci_Chat_StreamEvent.OneOf_Payload) -> Bool {
    guard case .actionProposal(let wrapper) = payload else { return false }
    if wrapper.hasProposal, !proposals.contains(where: { $0.id == wrapper.proposal.id }) {
      proposals.append(wrapper.proposal)
    }
    return true
  }

  /// One day's walking legs. A later event for the same day replaces it, so a
  /// resumed stream converges on the newest.
  private mutating func applyAccessibleRoute(_ payload: Loci_Chat_StreamEvent.OneOf_Payload) -> Bool {
    guard case .accessibleRoute(let route) = payload else { return false }
    if route.day >= 1 { accessibleRoutes[Int(route.day)] = route }
    return true
  }

  /// A turn that lost its stream after the hotel report arrived is finished:
  /// the report is the whole answer (no itinerary or places follow it), and
  /// the session keeps only the question and the verdict, so asking the
  /// server would never find a result. True when it settled the turn.
  mutating func settleDetachedReport() -> Bool {
    guard isActive, hotelReport != nil else { return false }
    status = .completed
    return true
  }

  /// A hotel comparison. A replayed or regenerated report replaces the one before it.
  private mutating func applyHotelComparison(_ payload: Loci_Chat_StreamEvent.OneOf_Payload) -> Bool {
    guard case .hotelComparison(let wrapper) = payload else { return false }
    if wrapper.hasReport, !wrapper.report.hotels.isEmpty { hotelReport = wrapper.report }
    return true
  }

  private mutating func applyGastronomy(_ payload: Loci_Chat_StreamEvent.OneOf_Payload) -> Bool {
    guard case .gastronomy(let section) = payload else { return false }
    if section.hasGastronomy, !section.gastronomy.dishes.isEmpty { gastronomy = section.gastronomy }
    return true
  }

  /// A multi-city event: the ROUTE, or one city's event, which builds that
  /// city's state. A city's error is that city's; the search goes on. Returns
  /// false for anything else, which applies to the search as it always did.
  private mutating func applyMultiCity(_ event: Loci_Chat_StreamEvent, _ payload: Loci_Chat_StreamEvent.OneOf_Payload) -> Bool {
    if case .route(let route) = payload {
      absorb(route: route)
      return true
    }
    guard event.hasStopIndex, let i = stops.firstIndex(where: { $0.index == Int(event.stopIndex) }) else { return false }
    if case .error(let error) = payload {
      stops[i].error = error.userMessage.isEmpty ? "This city could not be planned." : error.userMessage
      return true
    }
    var inner = event
    inner.clearStopIndex()
    inner.eventID = ""  // already de-duplicated by the search
    stops[i].state.apply(inner)
    // The first city with a result stands in for the flat fields, so every
    // existing view — and Save and Share — has something even if an earlier
    // city failed.
    if let first = stops.first(where: { $0.error == nil && $0.state.hasResult }), first.index == stops[i].index {
      adoptFirstStop(first.state)
    }
    return true
  }

  /// A city still planning when the search completes never will: its error
  /// may have been lost with its own deadline.
  private mutating func failUnfinishedStops() {
    for i in stops.indices where stops[i].error == nil && !stops[i].state.hasResult {
      stops[i].error = "We couldn't plan \(stops[i].cityName) this time."
    }
  }

  /// A ROUTE builds the cities; the one carrying the trip id keeps what each already has.
  private mutating func absorb(route: Loci_Chat_RoutePayload) {
    self.route = route
    stops = route.stops.map { ref in
      var stop = stops.first { $0.index == Int(ref.index) }
        ?? StopResult(index: Int(ref.index), cityName: ref.cityName, sessionId: ref.sessionID, dayNumbers: ref.dayNumbers.map(Int.init))
      stop.cityName = ref.cityName
      stop.sessionId = ref.sessionID
      stop.dayNumbers = ref.dayNumbers.map(Int.init)
      stop.state.cityName = ref.cityName
      stop.state.sessionId = ref.sessionID
      return stop
    }
  }

  private mutating func adoptFirstStop(_ first: SearchState) {
    if let itinerary = first.itinerary { self.itinerary = itinerary }
    if !first.generalPOIs.isEmpty { generalPOIs = first.generalPOIs }
    if !first.hotels.isEmpty { hotels = first.hotels }
    if !first.restaurants.isEmpty { restaurants = first.restaurants }
    if !first.activities.isEmpty { activities = first.activities }
    if let gastronomy = first.gastronomy { self.gastronomy = gastronomy }
    if let city = first.cityData { cityData = city }
    if first.plannedDays > 0 { plannedDays = first.plannedDays }
  }

  private mutating func absorb(city: Loci_City_GeneralCityData?) {
    guard let city else { return }
    cityData = city
    if cityName == nil, !city.city.isEmpty { cityName = city.city }
  }
}

nonisolated extension Loci_Chat_StreamEvent.OneOf_Payload {
  var caseName: String {
    switch self {
    case .start: "start"
    case .token: "token"
    case .partial: "partial"
    case .cityData: "city_data"
    case .itinerary: "itinerary"
    case .generalPois: "general_pois"
    case .hotels: "hotels"
    case .restaurants: "restaurants"
    case .activities: "activities"
    case .progress: "progress"
    case .error: "error"
    case .complete: "complete"
    case .route: "route"
    case .gastronomy: "gastronomy"
    case .actionProposal: "action_proposal"
    case .accessibleRoute: "accessible_route"
    case .hotelComparison: "hotel_comparison"
    case .tripEdit: "trip_edit"
    case .tripPick: "trip_pick"
    }
  }
}

nonisolated extension Loci_Chat_DomainType {
  /// The lowercase names web puts in the `domain` query item.
  var routeName: String {
    switch self {
    case .accommodation: "accommodation"
    case .dining: "dining"
    case .activities: "activities"
    case .itinerary: "itinerary"
    case .transport: "transport"
    case .gastronomy: "gastronomy"
    default: "general"
    }
  }
}

nonisolated extension Loci_Poi_POIDetailedInfo {
  /// A key for ForEach and map selection. The server sometimes sends places
  /// with no id, so those fall back to name plus coordinates.
  var stableID: String { id.isEmpty ? "\(name)|\(latitude)|\(longitude)" : id }
}

nonisolated extension Loci_Chat_AiCityResponse {
  /// Web's `responseHasContent`: a COMPLETE with an empty result must not wipe
  /// what the itinerary event already delivered.
  var hasContent: Bool {
    !pointsOfInterest.isEmpty || !hotels.isEmpty || !restaurants.isEmpty || !activities.isEmpty
      || (hasItineraryResponse && !itineraryResponse.pointsOfInterest.isEmpty)
      || (hasGastronomy && !gastronomy.dishes.isEmpty)
  }
}
