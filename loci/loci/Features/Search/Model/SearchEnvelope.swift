import Foundation
import LociConnectProto
import SwiftProtobuf

/// What survives the app being suspended or killed mid-search: enough to
/// reattach (session id + resume token) and to rebuild the request. Mirrors
/// web's `sessionStorage["active_streaming_session"]` envelope.
nonisolated struct SearchEnvelope: Codable, Equatable, Sendable {
  var sessionId: String?
  var requestId: String
  var profileId: String?
  var lastEventId: String?
  var query: String
  var cityName: String?
  var domain: String?
  var latitude: Double?
  var longitude: Double?
  var startedAt: Date
  var finished: Bool
  var notified: Bool
  /// A multi-city search from the stop builder, in the traveller's order.
  var stops: [StopInput]?
  /// Let the server reorder `stops` into a sensible route.
  var suggestOrder: Bool?
  /// A multi-city search's route (serialized RoutePayload), kept so a resume
  /// after it still knows the cities.
  var routeData: Data?
  /// The trip this search is about: its turns propose changes to it (ChatRequest.trip_id).
  var tripId: String?
  /// "search" when the traveller chose to search rather than edit, else nil.
  var intent: String?
  /// Set: this request says it can draw trip edits, and where.
  var surface: TripTurnSurface?
  /// True while every event received so far is a trip event and one has arrived.
  var tripOnly: Bool?
}

/// One city of a multi-city search, as the stop builder hands it over.
nonisolated struct StopInput: Codable, Equatable, Hashable, Sendable {
  var cityName: String
  var nights: Int?
}

/// Files in Application Support: the active search's envelope, and the last
/// finished search's result, because GetChatSession cannot return hotel,
/// restaurant or activity lists (the proto AiCityResponse has no fields for them).
nonisolated struct SearchStore: Sendable {
  let directory: URL

  init(directory: URL? = nil) {
    self.directory =
      directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appending(path: "search")
  }

  private var envelopeURL: URL { directory.appending(path: "active-search.json") }

  private func resultURL(_ sessionId: String) -> URL { directory.appending(path: "result-\(sessionId).bin") }

  /// A hotel comparison, beside its session's result: AiCityResponse has no field for one.
  private func reportURL(_ sessionId: String) -> URL { directory.appending(path: "hotel-report-\(sessionId).bin") }

  /// A multi-city search's route, beside its first city's result (same session id).
  private func routeURL(_ sessionId: String) -> URL { directory.appending(path: "route-\(sessionId).bin") }

  func loadEnvelope() -> SearchEnvelope? {
    guard let data = try? Data(contentsOf: envelopeURL) else { return nil }
    return try? JSONDecoder().decode(SearchEnvelope.self, from: data)
  }

  func save(_ envelope: SearchEnvelope) {
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    guard let data = try? JSONEncoder().encode(envelope) else { return }
    try? data.write(to: envelopeURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
  }

  func clearEnvelope() { try? FileManager.default.removeItem(at: envelopeURL) }

  /// Keep one finished result per session, as the pieces the page needs.
  func saveResult(_ state: SearchState) {
    guard let sessionId = state.sessionId else { return }
    var snapshot = Loci_Chat_StreamEvent()
    var payload = Loci_Chat_AiCityResponse()
    if let itinerary = state.itinerary { payload = itinerary }
    if let city = state.cityData, !payload.hasGeneralCityData { payload.generalCityData = city }
    payload.hotels = state.hotels
    payload.restaurants = state.restaurants
    payload.activities = state.activities
    if payload.pointsOfInterest.isEmpty { payload.pointsOfInterest = state.generalPOIs }
    if let gastronomy = state.gastronomy, !payload.hasGastronomy { payload.gastronomy = gastronomy }
    payload.sessionID = sessionId
    snapshot.complete.result = payload
    snapshot.complete.sessionID = sessionId
    snapshot.message = state.text
    // Where the live answer carries it too, so it reads back the same way.
    if let tripID = state.savedTripID { snapshot.navigation.queryParams["tripId"] = tripID }
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try? snapshot.serializedData().write(to: resultURL(sessionId), options: .atomic)
    // A later turn in the same session that brought no report takes the old one away.
    if let report = state.hotelReport {
      try? report.serializedData().write(to: reportURL(sessionId), options: .atomic)
    } else {
      try? FileManager.default.removeItem(at: reportURL(sessionId))
    }

    // A multi-city search keeps each city as its own result (each city has
    // its own session) and the route that ties them together.
    guard state.isMultiCity, let route = state.route else { return }
    for stop in state.stops where stop.error == nil && stop.state.hasResult && stop.sessionId != sessionId {
      saveResult(stop.state)
    }
    try? route.serializedData().write(to: routeURL(sessionId), options: .atomic)
  }

  /// Rebuild a finished search from disk, if this device ran it.
  func loadResult(for link: SessionLink) -> SearchState? {
    guard let data = try? Data(contentsOf: resultURL(link.sessionId)),
      let snapshot = try? Loci_Chat_StreamEvent(serializedBytes: data)
    else { return nil }
    var state = SearchState.restored(link: link, result: snapshot.complete.result, text: snapshot.message)
    state.savedTripID = SearchState.tripID(from: snapshot)
    // The report comes back without its proposal (those expire): Add then asks which trip.
    if let data = try? Data(contentsOf: reportURL(link.sessionId)) {
      state.hotelReport = try? Loci_Chat_HotelComparisonReport(serializedBytes: data)
    }
    if let routeData = try? Data(contentsOf: routeURL(link.sessionId)),
      let route = try? Loci_Chat_RoutePayload(serializedBytes: routeData)
    {
      state.restoreCities(route: route) { ref in
        // The first city's result is this file; the others have their own.
        let cityLink = SessionLink(destination: link.destination, sessionId: ref.sessionID, cityName: ref.cityName, domain: link.domain)
        return ref.sessionID == link.sessionId ? SearchState.restored(link: cityLink, result: snapshot.complete.result) : loadResult(for: cityLink)
      }
    }
    return state
  }
}

nonisolated extension SearchState {
  /// A finished multi-city search's cities, each rebuilt from its own saved result.
  mutating func restoreCities(route: Loci_Chat_RoutePayload, result: (Loci_Chat_StopRef) -> SearchState?) {
    self.route = route
    stops = route.stops.map { ref in
      var stop = StopResult(index: Int(ref.index), cityName: ref.cityName, sessionId: ref.sessionID, dayNumbers: ref.dayNumbers.map(Int.init))
      if let restored = result(ref) {
        stop.state = restored
      } else {
        stop.error = "This city's plan isn't saved on this phone."
      }
      return stop
    }
  }

  /// A hotel comparison this phone did not run, rebuilt from its session's
  /// thread. The question is the newest message with links in it and the
  /// verdict the first reply to it, so a follow-up asked in the same thread is
  /// not taken for the verdict. A thread without links falls back to its
  /// newest reply. Nil when there is no reply. Proactive messages are not
  /// replies.
  static func restoredComparison(link: SessionLink, history: [Loci_Chat_ConversationMessage]) -> SearchState? {
    let isReply: (Loci_Chat_ConversationMessage) -> Bool = {
      $0.role == .assistant && $0.origin != .proactive && !$0.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    let hasLink: (Loci_Chat_ConversationMessage) -> Bool = { $0.role == .user && $0.content.contains("https://") }
    let replyIndex: Int
    if let questionIndex = history.lastIndex(where: hasLink),
      let reply = history[(questionIndex + 1)...].firstIndex(where: isReply)
    {
      replyIndex = reply
    } else if let newest = history.lastIndex(where: isReply) {
      replyIndex = newest
    } else {
      return nil
    }
    var state = SearchState()
    state.sessionId = link.sessionId
    state.destination = link.destination
    state.domain = link.domain
    state.cityName = link.cityName
    state.query = history[..<replyIndex].last(where: { $0.role == .user })?.content ?? ""
    state.comparisonVerdict = history[replyIndex].content
    state.status = .completed
    return state
  }

  /// A finished search rebuilt from a saved or server-side `AiCityResponse`.
  static func restored(link: SessionLink, result: Loci_Chat_AiCityResponse, text: String = "") -> SearchState {
    var state = SearchState()
    state.sessionId = link.sessionId
    state.destination = link.destination
    state.domain = link.domain
    state.cityName = link.cityName ?? (result.generalCityData.city.isEmpty ? nil : result.generalCityData.city)
    state.text = text
    state.status = .completed
    if result.hasGeneralCityData { state.cityData = result.generalCityData }
    state.adopt(result)
    // A phone copy saved before proto v5.22 kept a list in points_of_interest.
    switch link.destination {
    case .itinerary: break
    case .hotels: if state.hotels.isEmpty { state.hotels = result.pointsOfInterest }
    case .restaurants: if state.restaurants.isEmpty { state.restaurants = result.pointsOfInterest }
    case .activities: if state.activities.isEmpty { state.activities = result.pointsOfInterest }
    }
    return state
  }
}
