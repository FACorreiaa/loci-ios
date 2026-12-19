import Connect
import Foundation
import LociConnectProto
import SwiftProtobuf

/// LocalContextService calls that are not the results-page context
/// (`ResultsAPI.localContext`/`fxRates`) or the here-brief (`HereBriefModel`).
nonisolated enum LocalContextAPI {
  /// web: useGoScore{lat, lon}. The server names the city it scored.
  static func goScore(latitude: Double, longitude: Double) async throws -> (score: Loci_Localcontext_GoScore, cityName: String)? {
    var request = Loci_Localcontext_GetGoScoreRequest()
    request.latitude = latitude
    request.longitude = longitude
    let response = try await rpc("Could not work out a GoScore.", request) {
      await SettingsClients.localContext.getGoScore(request: $0, headers: [:])
    }
    guard response.hasScore else { return nil }
    return (response.score, response.cityName)
  }

  /// web: useDriveCost(distanceKm). No currency: the server picks from the account.
  static func driveCost(km: Double) async throws -> Loci_Localcontext_DriveCostEstimate? {
    var request = Loci_Localcontext_EstimateDriveCostRequest()
    request.distanceKm = km
    let response = try await rpc("Could not estimate fuel.", request) {
      await SettingsClients.localContext.estimateDriveCost(request: $0, headers: [:])
    }
    return response.hasEstimate ? response.estimate : nil
  }

  /// Place hero (web: usePlaceBrief). Not through `rpc`, which folds
  /// `Unimplemented` into a message: here it means the server's switch is
  /// off, and Discover keeps its old layout.
  static func placeBrief(_ request: Loci_Localcontext_GetPlaceBriefRequest) async -> PlaceCall<Loci_Localcontext_PlaceBrief> {
    PlaceCall(await withAuthRetry { await SettingsClients.localContext.getPlaceBrief(request: request, headers: [:]) })
  }

  /// Highlights by the brief's resolved city (v1 has no radius search).
  static func placeHighlights(cityID: String, limit: Int32 = 8) async -> PlaceCall<[Loci_Localcontext_PlaceHighlight]> {
    var request = Loci_Localcontext_GetPlaceHighlightsRequest()
    request.where = .cityID(cityID)
    request.limit = limit
    let response = await withAuthRetry { [request] in await SettingsClients.localContext.getPlaceHighlights(request: request, headers: [:]) }
    return PlaceCall(response).map { $0.highlights }
  }
}

/// A place call's outcome, by what the screen does with it.
nonisolated enum PlaceCall<Value: Sendable>: Sendable {
  case ok(Value)
  /// `Unimplemented`: the feature is off on this server.
  case off
  /// `NotFound`: nothing for this place (gastronomy: not written yet).
  case notFound
  case failed

  func map<T: Sendable>(_ transform: (Value) -> T) -> PlaceCall<T> {
    switch self {
    case .ok(let value): .ok(transform(value))
    case .off: .off
    case .notFound: .notFound
    case .failed: .failed
    }
  }
}

nonisolated extension PlaceCall where Value: SwiftProtobuf.Message {
  init(_ response: ResponseMessage<Value>) {
    if let message = response.message {
      self = .ok(message)
      return
    }
    switch response.error?.code {
    case .unimplemented: self = .off
    case .notFound: self = .notFound
    default: self = .failed
    }
  }
}
