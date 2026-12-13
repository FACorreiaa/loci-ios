import CoreLocation
import MapKit
import SwiftUI

/// How a stop reads at a glance, on its pin and on its row.
nonisolated enum LiveStopRole: Equatable, Sendable {
  /// The stop the route goes to first: the one strong colour on the screen.
  case next
  case upcoming
  case done
  case skipped
  /// Nothing says where it is, so it has a row and no pin.
  case offRoute
}

/// One stop's pin: its letter, where it draws and how it reads.
nonisolated struct LiveDayPin: Identifiable, Equatable, Sendable {
  let id: String
  let letter: String
  let name: String
  let role: LiveStopRole
  let isDoubtful: Bool
  let latitude: Double
  let longitude: Double

  var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }

  /// Letters follow the day's order, counting every stop, so a pin and its
  /// row always carry the same one and a tick does not rename the rest.
  static func role(of stop: LiveStop, nextID: String?) -> LiveStopRole {
    switch stop.status {
    case .done: .done
    case .skipped: .skipped
    case .open: stop.place == nil ? .offRoute : (stop.id == nextID ? .next : .upcoming)
    }
  }

  static func pins(stops: [LiveStop], nextID: String?) -> [LiveDayPin] {
    stops.enumerated().compactMap { index, stop in
      guard let coordinate = stop.coordinate else { return nil }
      return LiveDayPin(
        id: stop.id,
        letter: LiveDayFormat.letter(index),
        name: stop.name,
        role: role(of: stop, nextID: nextID),
        isDoubtful: stop.isDoubtful,
        latitude: coordinate.latitude,
        longitude: coordinate.longitude
      )
    }
  }
}

/// The map behind the stop sheet: the day's route on real streets, a lettered
/// pin per stop, the hotel, the start and the phone.
struct LiveDayMap: View {
  let store: LiveDayStore
  @Binding var selectedID: String?
  @Binding var camera: MapCameraPosition
  /// The traveller is choosing a start: the next tap on the map is it.
  var isPickingStart = false
  /// Imagery only, for UI tests: see `LiveDayView.Initial.bareMap`.
  var isBare = false
  var onPick: (CLLocationCoordinate2D) -> Void = { _ in }
  /// A finger held on the map: a point to add to the day. Nil when the
  /// traveller cannot add stops.
  var onHold: ((CLLocationCoordinate2D) -> Void)?

  @State private var mapPointsPerPoint: Double?
  @State private var mapWidth: Double = 0
  /// PinSpread's layout for the zoom in hand, kept between renders.
  @State private var spread: [String: CLLocationCoordinate2D] = [:]

  private struct SpreadKey: Equatable {
    let pins: [LiveDayPin]
    let mapPointsPerPoint: Double?
  }

  var body: some View {
    let pins = LiveDayPin.pins(stops: store.stops, nextID: store.plan.first?.toStopID)
    MapReader { proxy in
      Map(position: $camera, selection: $selectedID) {
        LiveDayMapContent(
          legs: store.route,
          pins: pins,
          places: store.shownPlaces,
          spread: spread,
          selectedID: selectedID,
          hotel: store.model?.hotel,
          origin: store.origin,
          here: store.location.coordinate
        )
      }
      .mapStyle(isBare ? .imagery : .standard(elevation: .flat, emphasis: .muted, pointsOfInterest: .including([.publicTransport])))
      .mapControls {
        MapCompass()
        MapScaleView()
      }
      .onMapCameraChange(frequency: .onEnd) { context in
        if mapWidth > 0 { mapPointsPerPoint = context.rect.size.width / mapWidth }
      }
      .onGeometryChange(for: Double.self, of: { $0.size.width }) { mapWidth = $0 }
      .onChange(of: SpreadKey(pins: pins, mapPointsPerPoint: mapPointsPerPoint), initial: true) {
        guard let mapPointsPerPoint else { return }
        spread = PinSpread.coordinates(for: pins.map { PinSpread.Input(id: $0.id, coordinate: $0.coordinate) }, mapPointsPerPoint: mapPointsPerPoint)
      }
      .gesture(
        SpatialTapGesture().onEnded { tap in
          if let coordinate = proxy.convert(tap.location, from: .local) { onPick(coordinate) }
        },
        including: isPickingStart ? .all : .subviews
      )
      .gesture(
        MapHoldGesture(isEnabled: onHold != nil && !isPickingStart) { point in
          if let coordinate = proxy.convert(point, from: .local) { onHold?(coordinate) }
        }
      )
    }
    .accessibilityIdentifier("live-map")
  }

  /// How far a held finger may wander and still mean that point.
  static let holdSlop: CGFloat = 12

  /// A frame around the whole day: every stop, the start and the hotel.
  static func frame(for store: LiveDayStore, in window: LiveMapWindow) -> MKMapRect? {
    var points = store.stops.compactMap(\.coordinate)
    if let origin = store.origin { points.append(origin.coordinate) }
    if let hotel = store.model?.hotel { points.append(hotel.coordinate) }
    return frame(around: points).map(window.rect(showing:))
  }

  /// The smallest rect holding the points, with a margin so pins clear the
  /// edges. A single point gets a few streets around it.
  nonisolated static func frame(around points: [CLLocationCoordinate2D]) -> MKMapRect? {
    guard let first = points.first else { return nil }
    var rect = MKMapRect(origin: MKMapPoint(first), size: MKMapSize(width: 0, height: 0))
    for point in points.dropFirst() {
      rect = rect.union(MKMapRect(origin: MKMapPoint(point), size: MKMapSize(width: 0, height: 0)))
    }
    let streets = MKMapPointsPerMeterAtLatitude(first.latitude) * 400
    let margin = max(max(rect.size.width, rect.size.height) * 0.12, streets)
    return rect.insetBy(dx: -margin, dy: -margin)
  }
}

/// The part of the map nothing covers: under the day switcher, above the sheet.
nonisolated struct LiveMapWindow: Equatable, Sendable {
  /// The whole map, edge to edge.
  var size: CGSize
  /// Covered at the top (the bar and the day switcher) and at the bottom (the sheet).
  var top: CGFloat
  var bottom: CGFloat

  /// The rect to hand the camera so that `content` fills the free part of
  /// the map and none of it sits under the sheet. MapKit fits a rect to the
  /// whole view, so the rect is grown by what is covered.
  func rect(showing content: MKMapRect) -> MKMapRect {
    let free = size.height - top - bottom
    guard size.width > 0, free > 80, content.size.width > 0, content.size.height > 0 else { return content }
    // First the shape of the free part, so the fit is the same on both axes.
    var fitted = content
    let shape = Double(size.width / free)
    if fitted.size.width / fitted.size.height < shape {
      let width = fitted.size.height * shape
      fitted = fitted.insetBy(dx: -(width - fitted.size.width) / 2, dy: 0)
    } else {
      let height = fitted.size.width / shape
      fitted = fitted.insetBy(dx: 0, dy: -(height - fitted.size.height) / 2)
    }
    let perPoint = fitted.size.height / Double(free)
    return MKMapRect(
      x: fitted.origin.x,
      y: fitted.origin.y - Double(top) * perPoint,
      width: fitted.size.width,
      height: fitted.size.height + Double(top + bottom) * perPoint
    )
  }
}

/// What the live day draws on its map.
struct LiveDayMapContent: MapContent {
  let legs: [LiveDayStore.Leg]
  let pins: [LiveDayPin]
  /// The search's other places, when they are shown.
  var places: [DayPlace] = []
  var spread: [String: CLLocationCoordinate2D] = [:]
  var selectedID: String?
  var hotel: LiveHotel?
  var origin: ResolvedOrigin?
  var here: CLLocationCoordinate2D?

  var body: some MapContent {
    // The leg to the next stop is drawn last, on top, in the one strong colour.
    ForEach(Array(legs.enumerated().reversed()), id: \.element.id) { index, leg in
      MapPolyline(coordinates: Self.line(leg))
        .stroke(index == 0 ? Color.lociPrimary : Color.lociInk.opacity(0.5), style: Self.stroke(leg, isNext: index == 0))
        .mapOverlayLevel(level: .aboveRoads)
    }
    // Under the day's own pins.
    ForEach(places) { place in
      Annotation(place.name, coordinate: place.coordinate, anchor: .center) {
        LivePlacePin(kind: place.kind, isSelected: place.pinID == selectedID)
          .accessibilityElement()
          .accessibilityLabel(place.name)
          .accessibilityValue(place.kind.label)
          .accessibilityAddTraits(place.pinID == selectedID ? [.isButton, .isSelected] : .isButton)
          .accessibilityIdentifier("live-place-pin-\(place.id)")
      }
      .annotationTitles(.hidden)
      .tag(place.pinID)
    }
    if let hotel {
      Annotation(hotel.name, coordinate: hotel.coordinate, anchor: .center) { LiveHotelPin(isStart: origin?.choice == .hotel) }
        .annotationTitles(.hidden)
    }
    if let origin, Self.showsStartPin(origin) {
      Annotation(origin.name, coordinate: origin.coordinate, anchor: .center) { LiveStartPin() }
        .annotationTitles(.hidden)
    }
    ForEach(pins) { pin in
      Annotation(pin.name, coordinate: spread[pin.id] ?? pin.coordinate, anchor: .center) {
        LiveStopBadge(letter: pin.letter, role: pin.role, isDoubtful: pin.isDoubtful, isSelected: pin.id == selectedID, onMap: true)
          .accessibilityElement()
          .accessibilityLabel(pin.name)
          .accessibilityValue(pin.letter)
          .accessibilityAddTraits(pin.id == selectedID ? [.isButton, .isSelected] : .isButton)
          .accessibilityIdentifier("live-pin-\(pin.id)")
      }
      .annotationTitles(.hidden)
      .tag(pin.id)
    }
    if let here {
      Annotation("You are here", coordinate: here, anchor: .center) { LiveHereDot() }
        .annotationTitles(.hidden)
    }
  }

  /// The streets Apple gave, or a straight line while there is no answer.
  static func line(_ leg: LiveDayStore.Leg) -> [CLLocationCoordinate2D] {
    if let coordinates = leg.route?.coordinates, coordinates.count > 1 { return coordinates }
    return [leg.plan.from.coordinate, leg.plan.to.coordinate]
  }

  /// Dashed for an estimate, a doubtful stop, and a leg with no line to
  /// draw (transit, or directions still on their way).
  static func isDashed(_ leg: LiveDayStore.Leg) -> Bool {
    leg.isDashed || (leg.route?.coordinates.count ?? 0) < 2
  }

  static func stroke(_ leg: LiveDayStore.Leg, isNext: Bool) -> StrokeStyle {
    let width: CGFloat = isNext ? 6 : 4
    return isDashed(leg)
      ? StrokeStyle(lineWidth: width - 1, lineCap: .round, lineJoin: .round, dash: [1, 9])
      : StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round)
  }

  /// A searched place or a point on the map has nothing else marking it.
  static func showsStartPin(_ origin: ResolvedOrigin) -> Bool {
    switch origin.choice {
    case .place, .mapPoint: true
    case .myLocation, .hotel, .stop: false
    }
  }
}

/// A stop's lettered disc, on the map and at the head of its row.
struct LiveStopBadge: View {
  let letter: String
  let role: LiveStopRole
  var isDoubtful = false
  var isSelected = false
  /// On the map the disc carries a paper rim and a shadow to lift it off the streets.
  var onMap = false

  @ScaledMetric(relativeTo: .caption2) private var diameter: CGFloat = 26
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    // Larger text grows the disc, up to a point: past it the pins hide the streets.
    let size = min(diameter, 40) + (isSelected && onMap ? 8 : 0)
    ZStack {
      Circle().fill(fill)
      if role == .done {
        Image(systemName: "checkmark").font(.system(size: size * 0.42, weight: .bold)).foregroundStyle(ink)
      } else {
        LiveBadgeLetter(letter: letter, size: isSelected && onMap ? 13 : 11, color: ink).frame(width: size * 0.7, height: size * 0.7)
      }
    }
    .frame(width: size, height: size)
    .overlay { Circle().strokeBorder(rim, style: StrokeStyle(lineWidth: onMap ? 2 : 1, dash: isDoubtful ? [3, 3] : [])) }
    .shadow(color: .black.opacity(onMap ? 0.22 : 0), radius: 2, y: 1)
    .animation(reduceMotion ? nil : LociTheme.selectionSettle, value: isSelected)
    .accessibilityHidden(!onMap)
  }

  private var fill: Color {
    switch role {
    case .next: .lociPrimary
    case .upcoming: .lociInk
    case .done, .skipped: .lociMuted
    case .offRoute: .clear
    }
  }

  private var ink: Color {
    switch role {
    case .next: .lociOnPrimary
    case .upcoming: .lociPaper
    case .done, .skipped, .offRoute: .lociMutedInk
    }
  }

  private var rim: Color {
    switch role {
    case .next, .upcoming: onMap ? .lociPaper : .clear
    case .done, .skipped, .offRoute: .lociBorder
    }
  }
}

/// The letter on a stop's disc, drawn as part of it rather than as words:
/// VoiceOver hears it with the stop's name, from the row or the pin. It
/// follows the text size and shrinks to stay on the disc.
private struct LiveBadgeLetter: View {
  let letter: String
  let size: CGFloat
  let color: Color

  var body: some View {
    Canvas { context, area in
      let text = context.resolve(Text(letter).font(.lociCoord(size, relativeTo: .caption)).foregroundStyle(color))
      let needs = text.measure(in: CGSize(width: 200, height: 200))
      guard needs.width > 0, needs.height > 0 else { return }
      let scale = min(1, area.width / needs.width)
      context.translateBy(x: area.width / 2, y: area.height / 2)
      context.scaleBy(x: scale, y: scale)
      context.draw(text, at: .zero, anchor: .center)
    }
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }
}

/// Where the trip sleeps.
struct LiveHotelPin: View {
  var isStart = false

  @ScaledMetric(relativeTo: .caption2) private var side: CGFloat = 26

  var body: some View {
    Image(systemName: "bed.double.fill")
      .font(.system(size: min(side, 40) * 0.42, weight: .semibold))
      .foregroundStyle(Color.lociInk)
      .frame(width: min(side, 40), height: min(side, 40))
      .background(Color.lociCard, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
      .overlay {
        RoundedRectangle(cornerRadius: 7, style: .continuous)
          .strokeBorder(isStart ? Color.lociInk : Color.lociBorder, lineWidth: isStart ? 2 : 1)
      }
      .shadow(color: .black.opacity(0.18), radius: 2, y: 1)
      .accessibilityLabel(isStart ? "Hotel, where the route starts" : "Hotel")
  }
}

/// A start that is neither the phone, the hotel nor a stop.
struct LiveStartPin: View {
  var body: some View {
    Circle()
      .fill(Color.lociPaper)
      .frame(width: 16, height: 16)
      .overlay { Circle().strokeBorder(Color.lociInk, lineWidth: 4) }
      .shadow(color: .black.opacity(0.18), radius: 2, y: 1)
      .accessibilityLabel("Where the route starts")
  }
}

/// The phone.
struct LiveHereDot: View {
  var body: some View {
    Circle()
      .fill(Color.lociHolo)
      .frame(width: 16, height: 16)
      .overlay { Circle().strokeBorder(.white, lineWidth: 3) }
      .background { Circle().fill(Color.lociHolo.opacity(0.2)).frame(width: 36, height: 36) }
      .shadow(color: .black.opacity(0.2), radius: 2, y: 1)
  }
}
