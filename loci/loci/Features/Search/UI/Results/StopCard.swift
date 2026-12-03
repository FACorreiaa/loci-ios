import LociConnectProto
import SwiftUI

/// Web's `StopCard`: photo with the running index stamped on it, category
/// kicker, name, a two-line blurb and one meta row that depends on the domain.
struct StopCard: View {
  let stop: Loci_Poi_POIDetailedInfo
  let index: Int
  let color: Color
  let destination: SearchDestination
  var isSelected = false
  /// "Not for me". Offered only where the page can take the card away.
  var onDismiss: (() -> Void)?
  /// Links and edits for a stop on an itinerary page; nil elsewhere.
  var menu: StopMenu?
  var onSelect: () -> Void = {}

  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.openURL) private var openURL
  @State private var showingMatch = false
  @State private var addingToTrip = false

  /// Hotel cards have their own stay picker, so they offer no Add to trip.
  private var offersAddToTrip: Bool { destination != .hotels }

  /// At accessibility sizes the photo sits above the text, which gets the full width and more lines.
  private var isLarge: Bool { typeSize.isAccessibilitySize }
  private var category: String { stop.category.isEmpty ? destination.title : stop.category }

  /// Everything the card shows, read in one go: the label replaces the children.
  private var accessibilitySummary: String {
    var parts = ["\(index). \(stop.name)", category]
    if stop.rating > 0 { parts.append(String(localized: "Rated \(stop.rating.formatted(.number.precision(.fractionLength(1))))")) }
    if stop.showsMatchOnCard, let match = stop.matchLabel { parts.append(match) }
    if let meta = StopMeta.line(for: stop, destination: destination) { parts.append(meta) }
    // The card is one element, so its access notes have to be in its label.
    parts += stop.accessibilityNotes.bySeverity.prefix(2).map(\.spokenSummary)
    return parts.joined(separator: ", ")
  }

  var body: some View {
    Button(action: onSelect) {
      AdaptiveStack(alignment: .top, spacing: 12) {
        PlaceImage(stop: stop, index: index, color: color)
        VStack(alignment: .leading, spacing: 4) {
          HStack(alignment: .firstTextBaseline) {
            Label(category, systemImage: PlaceSymbol.name(for: stop.category))
              .lociCoordStyle(10).lineLimit(isLarge ? 2 : 1)
            Spacer(minLength: 4)
            if stop.showsMatchOnCard { MatchChip(place: stop) }
            if stop.rating > 0 { RatingChip(rating: stop.rating) }
          }
          Text(stop.name).font(.lociHeadline(16)).foregroundStyle(Color.lociInk).lineLimit(isLarge ? 4 : 2).multilineTextAlignment(.leading)
          if !stop.blurb.isEmpty {
            Text(stop.blurb).font(.lociCaption(13)).foregroundStyle(Color.lociMutedInk).lineLimit(isLarge ? 4 : 2).multilineTextAlignment(.leading)
          }
          if let meta = StopMeta.line(for: stop, destination: destination) {
            Text(meta).font(.lociCaption(12)).foregroundStyle(Color.lociForest).lineLimit(isLarge ? 2 : 1)
          }
          if !stop.accessibilityNotes.isEmpty {
            AccessibilityNotesList(notes: stop.accessibilityNotes, limit: 2).padding(.top, 4)
          }
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .lociCard(padding: 10)
      .overlay {
        RoundedRectangle(cornerRadius: LociTheme.cornerRadius, style: .continuous)
          .stroke(isSelected ? Color.lociForest : .clear, lineWidth: 2)
      }
    }
    .buttonStyle(.plain)
    .contextMenu {
      if let onDismiss {
        Button("Not for me", systemImage: "hand.thumbsdown", action: onDismiss)
      }
      if offersAddToTrip { Button("Add to trip", systemImage: "suitcase") { addingToTrip = true } }
      if let menu { menu.items(openURL: openURL) }
    }
    // The long-press menu is easy to miss, so the same items sit under a
    // visible button below the card.
    .safeAreaInset(edge: .bottom, alignment: .trailing, spacing: 2) {
      if let menu {
        Menu {
          menu.items(openURL: openURL)
        } label: {
          Label("More for \(stop.name)", systemImage: "ellipsis").labelStyle(.iconOnly)
            .font(.lociCaption(13).weight(.semibold)).foregroundStyle(Color.lociForest)
            .frame(minWidth: 44, minHeight: 32)
        }
      }
    }
    .accessibilityLabel(accessibilitySummary)
    .accessibilityHint("Shows details")
    .accessibilityActions {
      if stop.showsMatchOnCard { Button("Why it fits you") { showingMatch = true } }
      if let onDismiss { Button("Not for me", action: onDismiss) }
      if offersAddToTrip { Button("Add to trip") { addingToTrip = true } }
    }
    .sheet(isPresented: $showingMatch) { MatchReasonsSheet(place: stop) }
    .sheet(isPresented: $addingToTrip) { AddToTripSheet(stop: stop, cityName: "") }
  }
}

/// The 88-point photo. Credits come first (web renders `image_credits[0]`),
/// then a bare `images[0]`; with nothing, a gradient hashed from the place.
struct PlaceImage: View {
  let stop: Loci_Poi_POIDetailedInfo
  let index: Int
  let color: Color
  var size: CGFloat = 88

  /// The index stamp grows with its number (lociCoord scales relative to caption2).
  @ScaledMetric(relativeTo: .caption2) private var stamp: CGFloat = 22

  var body: some View {
    ZStack(alignment: .topLeading) {
      picture
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
      Text("\(index)")
        .font(.lociCoord(11)).foregroundStyle(LociTheme.stampInk)
        .frame(width: stamp, height: stamp)
        .background(color, in: Circle())
        .padding(6)
        .accessibilityHidden(true)
      if stop.imageCredits.first != nil {
        Image(systemName: "info.circle.fill")
          .font(.caption2).foregroundStyle(.white.opacity(0.9))
          .padding(5)
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
          .accessibilityLabel("Photo credit available")
      }
    }
    .frame(width: size, height: size)
  }

  @ViewBuilder private var picture: some View {
    if let url = stop.imageURL {
      AsyncImage(url: url) { phase in
        switch phase {
        case .success(let image): image.resizable().scaledToFill()
        case .failure: missing
        default: gradient
        }
      }
    } else {
      gradient
    }
  }

  private var missing: some View {
    gradient.overlay { Image(systemName: "photo.badge.exclamationmark").foregroundStyle(Color.lociPaper.opacity(0.8)) }
  }

  private var gradient: some View {
    let hash = stop.stableID.unicodeScalars.reduce(5381) { ($0 << 5) &+ $0 &+ Int($1.value) }
    let a = LociTheme.dayColors[abs(hash) % LociTheme.dayColors.count]
    let b = LociTheme.dayColors[abs(hash / 7) % LociTheme.dayColors.count]
    return LinearGradient(colors: [a, b], startPoint: .topLeading, endPoint: .bottomTrailing)
  }
}

struct RatingChip: View {
  let rating: Double

  var body: some View {
    Label(rating.formatted(.number.precision(.fractionLength(1))), systemImage: "star.fill")
      .font(.lociCaption(11)).foregroundStyle(Color.lociInk)
      .padding(.horizontal, 6).padding(.vertical, 2)
      .background(Color.lociSage, in: Capsule())
  }
}

/// SF Symbol for a category. Shared by Nearby and the result pages.
nonisolated enum PlaceSymbol {
  static func name(for category: String) -> String {
    switch category.lowercased() {
    case let c where c.contains("restaurant") || c.contains("food") || c.contains("cafe") || c.contains("dining"): "fork.knife"
    case let c where c.contains("hotel") || c.contains("accommodation") || c.contains("hostel"): "bed.double"
    case let c where c.contains("museum") || c.contains("gallery"): "building.columns"
    case let c where c.contains("park") || c.contains("nature") || c.contains("garden"): "tree"
    case let c where c.contains("bar") || c.contains("night") || c.contains("wine"): "wineglass"
    case let c where c.contains("church") || c.contains("cathedral") || c.contains("temple"): "building"
    case let c where c.contains("market") || c.contains("shop"): "basket"
    case let c where c.contains("beach") || c.contains("river") || c.contains("lake"): "water.waves"
    case let c where c.contains("view") || c.contains("lookout") || c.contains("hike"): "binoculars"
    default: "mappin"
    }
  }
}

/// The one meta line under a card, per domain (web's `meta` slot).
nonisolated enum StopMeta {
  static func line(for stop: Loci_Poi_POIDetailedInfo, destination: SearchDestination) -> String? {
    var parts: [String] = []
    switch destination {
    case .hotels:
      if stop.hasStarRating, !stop.starRating.isEmpty { parts.append("\(stop.starRating)★") }
      let amenities = stop.amenities.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
      if !amenities.isEmpty { parts.append(amenities.prefix(4).joined(separator: " · ")) }
    case .restaurants:
      if stop.hasCuisineType, !stop.cuisineType.isEmpty { parts.append(stop.cuisineType) }
      if let hours = todaysHours(stop.openingHours) { parts.append(hours) }
      if let price = price(stop) { parts.append(price) }
    case .activities:
      if !stop.category.isEmpty { parts.append(stop.category) }
      if let price = price(stop) { parts.append(price) }
    case .itinerary:
      if stop.distance > 0 { parts.append(distance(stop.distance)) }
      if let price = price(stop) { parts.append(price) }
    }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
  }

  /// "1.2 km", with the locale's decimal separator.
  static func distance(_ kilometers: Double, locale: Locale = .autoupdatingCurrent) -> String {
    Measurement(value: kilometers, unit: UnitLength.kilometers)
      .formatted(.measurement(width: .abbreviated, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(1))).locale(locale))
  }

  static func price(_ stop: Loci_Poi_POIDetailedInfo) -> String? {
    let value = stop.priceLevel.isEmpty ? stop.priceRange : stop.priceLevel
    return value.isEmpty ? nil : value
  }

  /// Today's entry of an `opening_hours` map keyed by weekday name, in any case.
  static func todaysHours(_ hours: [String: String], now: Date = Date(), calendar: Calendar = .current) -> String? {
    guard !hours.isEmpty else { return nil }
    // The server's keys are English; the phone's locale would name the day in its own language.
    var english = calendar
    english.locale = Locale(identifier: "en_US_POSIX")
    let weekday = english.weekdaySymbols[english.component(.weekday, from: now) - 1].lowercased()
    let short = String(weekday.prefix(3))
    if let match = hours.first(where: { $0.key.lowercased() == weekday || $0.key.lowercased() == short })?.value, !match.isEmpty {
      return "Today \(match)"
    }
    return nil
  }
}

nonisolated extension Loci_Poi_POIDetailedInfo {
  /// `description_poi` when the model filled it, else the generic description.
  var blurb: String { hasDescriptionPoi && !descriptionPoi.isEmpty ? descriptionPoi : description_p }

  /// The photo to show: a credited image first, then a bare URL.
  var imageURL: URL? {
    if let credited = imageCredits.first, let url = URL(string: credited.url), !credited.url.isEmpty { return url }
    if let bare = images.first(where: { !$0.isEmpty }) { return URL(string: bare) }
    return nil
  }

  var hasPhoto: Bool { imageURL != nil }
}

/// One day of stops with its header. Index stamps keep counting across days.
struct DaySection: View {
  let group: DayGroup
  let sequence: [String: Int]
  let destination: SearchDestination
  let showsDayLabel: Bool
  /// This day's walking legs, for a traveller with access needs.
  var route: Loci_Chat_AccessibleRoutePayload?
  /// How the day begins from the trip's stay, once the trip has one.
  var dayStart: Loci_Trip_DayStart?
  @Binding var selectedID: String?
  /// The "Not for me" action for a stop, where it can be waved away (a list,
  /// not an itinerary day); nil for a stop that offers none.
  var dismissAction: ((Loci_Poi_POIDetailedInfo) -> (() -> Void)?)?
  /// An itinerary stop's links and edits.
  var menu: ((Loci_Poi_POIDetailedInfo) -> StopMenu?)?
  /// Drawn under the day's stops: suggestions and "Add a place".
  var footer: AnyView?
  var onOpen: (Loci_Poi_POIDetailedInfo) -> Void

  private var color: Color { showsDayLabel ? LociTheme.dayColor(group.number) : LociTheme.listColor }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      if showsDayLabel {
        HStack(spacing: 8) {
          Circle().fill(color).frame(width: 10, height: 10).accessibilityHidden(true)
          Text("Day \(group.number)").font(.lociHeadline(15)).foregroundStyle(Color.lociInk)
          Text("^[\(group.stops.count) stop](inflect: true)").lociCoordStyle(10)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
      }
      if let route { RouteDaySummary(route: route) }
      if let dayStart { DayStartRow(start: dayStart, source: "itinerary") }
      ForEach(group.stops, id: \.stableID) { stop in
        if let leg = route?.leg(arrivingAt: stop) { WalkingLegRow(leg: leg) }
        StopCard(
          stop: stop,
          index: sequence[stop.stableID] ?? 0,
          color: color,
          destination: destination,
          isSelected: selectedID == stop.stableID,
          onDismiss: dismissAction?(stop),
          menu: menu?(stop),
        ) {
          selectedID = stop.stableID
          onOpen(stop)
        }
        .id(stop.stableID)
      }
      if let footer { footer }
    }
  }
}

/// A day's walking total and any warning about it (over the daily limit).
struct RouteDaySummary: View {
  let route: Loci_Chat_AccessibleRoutePayload

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      Label("About \(route.totalWalkMinutes) min of walking between stops", systemImage: "figure.walk")
        .font(.lociCaption(12)).foregroundStyle(Color.lociMutedInk)
      ForEach(Array(route.warnings.enumerated()), id: \.offset) { _, warning in
        Label(warning, systemImage: Loci_Poi_AccessibilityNoteSeverity.caution.symbol)
          .font(.lociCaption(12)).foregroundStyle(Color.lociInk)
          .symbolRenderingMode(.multicolor)
          .accessibilityLabel("\(Loci_Poi_AccessibilityNoteSeverity.caution.spoken): \(warning)")
      }
    }
  }
}
