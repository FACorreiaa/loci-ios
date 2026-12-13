import CoreLocation
import Foundation
import LociConnectProto
import Observation

/// Whether the search's other places are on the map, and the places once
/// they have been read. Kept with the day, so Overview and back keeps them.
@Observable @MainActor final class LiveDayPlaces {
  private(set) var isOn = false
  private(set) var isLoading = false
  private(set) var all: [DayPlace] = []

  @ObservationIgnored private let loader: DayPlacesLoader

  init(loader: DayPlacesLoader) { self.loader = loader }

  /// Shows or hides them. While there are none, turning them on reads the
  /// trip's searches; a failed read turns them off again and throws.
  func toggle(for trip: Loci_Trip_TripDraft) async throws {
    isOn.toggle()
    guard isOn, all.isEmpty, !isLoading else { return }
    isLoading = true
    defer { isLoading = false }
    do {
      all = try await loader.places(for: trip)
    } catch {
      isOn = false
      throw error
    }
  }
}

/// "Food & sights": the places the trip's search found besides its plan,
/// drawn around the day. One can be added where it costs the walk least, and
/// a hotel can become where the day starts.
extension LiveDayStore {
  static let noPlacesNotice = String(localized: "The search found no other places near this day.")
  static let placesFailedNotice = String(localized: "Couldn't load the search's other places. Try again.")

  /// The toggle is offered: a search is behind the trip.
  var offersPlaces: Bool { !DayPlacesLoader.sessions(of: trip).isEmpty }

  /// The places to draw: near this day, and not on the trip yet.
  var shownPlaces: [DayPlace] {
    guard places.isOn, !places.all.isEmpty, let model else { return [] }
    var onTrip = Set(trip.days.flatMap(\.stops).map { DayPlace.key($0.name) })
    if let hotel = model.hotel { onTrip.insert(DayPlace.key(hotel.name)) }
    // The start already has a pin of its own.
    if case .place(let name, _, _) = origin?.choice { onTrip.insert(DayPlace.key(name)) }
    let anchors = model.stops.compactMap(\.coordinate) + [model.hotel?.coordinate].compactMap(\.self)
    return DayPlaces.near(anchors, among: places.all, onTrip: onTrip)
  }

  /// The place a picked pin stands for; nil for a stop's pin.
  func place(pin id: String?) -> DayPlace? {
    guard let id, id.hasPrefix(DayPlace.pinPrefix) else { return nil }
    return shownPlaces.first { $0.pinID == id }
  }

  /// Where a place would go on this day, and what it would add to the walk.
  func insertion(of place: DayPlace) -> CheapestInsert? {
    // A stop still on its way to the server has no id to go after yet.
    let route = stops.filter { $0.isOnRoute && !ReorderQueue.isBeingAdded($0.id) }.compactMap { stop in
      stop.coordinate.map { CheapestInsert.Stop(id: stop.id, name: stop.name, coordinate: $0) }
    }
    return CheapestInsert.find(place.coordinate, route: route)
  }

  /// Shows or hides the places, and says why when there are none to show.
  func togglePlaces() async {
    do {
      try await places.toggle(for: trip)
      if places.isOn, !places.isLoading, shownPlaces.isEmpty { say(Self.noPlacesNotice) }
    } catch {
      say(Self.placesFailedNotice)
    }
  }

  /// Puts a place on the day, where it costs the walk least. Says where it
  /// went, for VoiceOver; nil when the day cannot change now.
  func add(_ place: DayPlace) -> String? {
    guard canReorder else { return nil }
    let at = insertion(of: place)
    add(TripEdits.stop(from: place.place), afterStopID: at?.afterStopID)
    guard let at, !at.afterName.isEmpty else { return String(localized: "\(place.name) added to the end of the day.") }
    return String(localized: "\(place.name) added to the day, after \(at.afterName).")
  }

  /// The day's route starts at a place.
  func startAt(_ place: DayPlace) -> OriginChoice {
    let choice = OriginChoice.place(name: place.name, latitude: place.place.latitude, longitude: place.place.longitude)
    setOrigin(choice)
    return choice
  }
}
