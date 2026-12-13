import Foundation
import LociConnectProto
import Observation

/// Add to trip, from a place's detail (web: AddToTripButton). Picks a trip
/// (the first by default) and a day (`AddToTripPayload.defaultDay`), and adds against a version
/// read the moment before (see `AddToTripFlow`).
@MainActor @Observable final class AddToTripStore {
  enum Phase: Equatable {
    case loading, loaded
    case failed(String)
  }

  let poi: Loci_Poi_POIDetailedInfo
  let cityName: String
  private(set) var trips: [Loci_Trip_TripDraft] = []
  private(set) var phase = Phase.loading
  private(set) var isAdding = false
  private(set) var isCreating = false
  /// Set once the place is in a trip; the sheet then offers "Open trip".
  private(set) var added: AddedStop?
  var error: String?

  var selectedTripID: String? {
    didSet { if oldValue != selectedTripID { selectedDayNumber = selectedTrip.flatMap { AddToTripPayload.defaultDay(of: $0, for: poi) } } }
  }

  /// By number, not id: the server gives every day a new id on each save.
  var selectedDayNumber: Int32?

  private let service: AddToTripService
  private let client: TripTrackingClient
  private let cache: LocalCache
  private let changes: TripListChanges

  init(
    poi: Loci_Poi_POIDetailedInfo,
    cityName: String,
    service: AddToTripService = ConnectAddToTripService(),
    client: TripTrackingClient = .live,
    cache: LocalCache = .shared,
    changes: TripListChanges = .shared
  ) {
    self.poi = poi
    self.cityName = cityName
    self.service = service
    self.client = client
    self.cache = cache
    self.changes = changes
  }

  /// Kept trips first, since those are the itineraries the user saved; each
  /// group keeps the server's order.
  nonisolated static func keptFirst(_ trips: [Loci_Trip_TripDraft]) -> [Loci_Trip_TripDraft] {
    trips.filter(\.hasSavedAt) + trips.filter { !$0.hasSavedAt }
  }

  var placeName: String { TripStopBuilder.name(for: poi) }
  var selectedTrip: Loci_Trip_TripDraft? { trips.first { $0.id == selectedTripID } }
  var selectedDay: Loci_Trip_TripDay? { selectedTrip?.days.first { $0.dayNumber == selectedDayNumber } }
  var canAdd: Bool { selectedDay != nil && !isAdding && !isCreating }
  /// The city a new trip would be for: the page's, else the place's own.
  var newTripCity: String { cityName.isEmpty ? poi.city : cityName }

  func load() async {
    do {
      trips = Self.keptFirst(try await service.trips())
      phase = .loaded
      if selectedTrip == nil { selectedTripID = trips.first?.id }
    } catch {
      guard !error.isCancellation else { return }
      phase = .failed(error.userMessage)
    }
  }

  /// Add to the chosen day. True once the place is in.
  @discardableResult func add() async -> Bool {
    guard canAdd, let tripID = selectedTripID, let dayNumber = selectedDayNumber else { return false }
    isAdding = true
    defer { isAdding = false }
    do {
      let result = try await AddToTripFlow.add(poi, tripID: tripID, dayNumber: dayNumber, service: service)
      adopt(result.trip)
      added = result
      await tellTheLists()
      Analytics.capture(.tripStopAdded, ["source": "place_detail"])
      return true
    } catch {
      guard !error.isCancellation else { return false }
      if (error as? AddToTripError) == .dayMissing { await load() }
      self.error = error.userMessage
      return false
    }
  }

  /// No trips yet: a new one for this city with the place on Day 1.
  @discardableResult func createTrip(userID: String?) async -> Bool {
    guard !isCreating, !isAdding else { return false }
    isCreating = true
    defer { isCreating = false }
    do {
      let trip = try await service.createTrip(AddToTripPayload.newTrip(for: poi, cityName: newTripCity, userID: userID))
      trips.insert(trip, at: 0)
      selectedTripID = trip.id
      added = AddedStop(trip: trip, dayNumber: trip.days.first?.dayNumber ?? 1)
      await tellTheLists()
      Analytics.capture(.tripStopAdded, ["source": "place_detail", "new_trip": true])
      return true
    } catch {
      guard !error.isCancellation else { return false }
      self.error = error.userMessage
      return false
    }
  }

  /// The server keeps a draft on any edit, so an add can move a trip into
  /// Kept: drop the filtered lists, rewrite "all", and only then signal, so a
  /// reader that reloads on the signal sees the new "all".
  private func tellTheLists() async {
    await TripListCache.invalidateFiltered(cache: cache)
    await TripListCache.refreshAll(using: client, cache: cache)
    changes.bump()
  }

  /// Keep the list's copy current, so the day rows show the new stop count.
  private func adopt(_ trip: Loci_Trip_TripDraft) {
    guard let index = trips.firstIndex(where: { $0.id == trip.id }) else { return }
    trips[index] = trip
  }
}
