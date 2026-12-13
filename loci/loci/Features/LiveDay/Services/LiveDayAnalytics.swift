import Foundation

/// What the live day reports, with the names and properties the web sends
/// (loci-client src/components/liveday). Counts and kinds only: no place
/// names and no coordinates leave the device.
enum LiveDayAnalytics {
  static func opened(_ store: LiveDayStore) {
    Analytics.screen("live_day")
    Analytics.capture(
      .liveDayOpened,
      openedProperties(
        dayNumber: store.model?.dayNumber,
        canEdit: store.canEdit,
        stops: store.stops,
        mode: store.mode,
        origin: store.origin
      )
    )
  }

  static func marked(_ status: LiveStopStatus) {
    Analytics.capture(.liveDayStopMarked, ["status": status.rawValue, "via": "row"])
  }

  static func modeChanged(_ mode: TravelMode) {
    Analytics.capture(.liveDayModeChanged, ["mode": mode.rawValue])
  }

  static func startChanged(_ choice: OriginChoice?) {
    Analytics.capture(.liveDayStartChanged, ["kind": kind(choice)])
  }

  /// `action`: move | move_day | remove, as on an itinerary page.
  static func edited(_ action: String, method: String? = nil) {
    var properties: [String: Any] = ["action": action, "surface": "live_day"]
    if let method { properties["method"] = method }
    Analytics.capture(.itineraryStopEdited, properties)
  }

  /// `method`: search | map_place, as on the web.
  static func added(knownPlace: Bool, method: String = "search") {
    Analytics.capture(.itineraryStopAdded, ["method": method, "known_place": knownPlace, "surface": "live_day"])
  }

  static func placesToggled(_ on: Bool) {
    Analytics.capture(.liveDayPlacesToggled, ["on": on])
  }

  static func openedGoogle(_ mode: TravelMode) {
    Analytics.capture(.itineraryGoogleLinkOpened, ["has_trip": true, "surface": "live_day", "mode": mode.rawValue])
  }

  static func openedAppleMaps(_ mode: TravelMode) {
    Analytics.capture(.liveDayAppleMapsOpened, ["mode": mode.rawValue])
  }

  nonisolated static func openedProperties(
    dayNumber: Int?,
    canEdit: Bool,
    stops: [LiveStop],
    mode: TravelMode,
    origin: ResolvedOrigin?
  ) -> [String: Any] {
    var properties: [String: Any] = [
      "access": canEdit ? "owner" : "read_only",
      "stops": stops.count,
      "open": stops.filter { $0.status == .open }.count,
      "mode": mode.rawValue,
      "start": origin.map { kind($0.choice) } ?? "none",
    ]
    if let dayNumber { properties["day"] = dayNumber }
    return properties
  }

  /// The web's `StartChoice.kind`; "default" when the traveller chose nothing.
  nonisolated static func kind(_ choice: OriginChoice?) -> String {
    switch choice {
    case .myLocation: "my_location"
    case .hotel: "hotel"
    case .stop: "stop"
    case .place: "place"
    case .mapPoint: "map_point"
    case nil: "default"
    }
  }
}
