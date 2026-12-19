import LociConnectProto
import SwiftUI

extension Font {
  /// The place hero's title: a bundled subset of Sofia Sans Extra Condensed
  /// 800 (docs/ios/ARCHITECTURE.md). Only for names `fitsTitleFont` accepts.
  static func lociPlaceTitle(_ size: CGFloat) -> Font {
    .custom("SofiaSansExtraCondensed-ExtraBold", size: size, relativeTo: .largeTitle)
  }
}

/// Discover's place hero (web: PlaceHero): the place full bleed, its name,
/// date and time there, and the weather now. Paint order: the photo's
/// dominant colour, then the photo the server blurred, then an obsidian scrim.
/// Obsidian in both appearances, like every hero band; no blur at run time.
struct PlaceHeroSection: View {
  let model: PlaceBriefModel
  let brief: Loci_Localcontext_PlaceBrief
  let now: Date

  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.dynamicTypeSize) private var typeSize

  private var zone: String { brief.city.timeZone }
  private var name: String { brief.city.name.isEmpty ? brief.place.locality : brief.city.name }

  var body: some View {
    ZStack(alignment: .bottomLeading) {
      backdrop
      LinearGradient(
        stops: [
          .init(color: Color.lociObsidian.opacity(0.05), location: 0),
          .init(color: Color.lociObsidian.opacity(0.35), location: 0.45),
          .init(color: Color.lociObsidian.opacity(0.9), location: 1),
        ],
        startPoint: .top,
        endPoint: .bottom
      )
      .accessibilityHidden(true)
      content.padding(.horizontal, LociTheme.defaultPadding).padding(.bottom, 16)
    }
    .frame(maxWidth: .infinity)
    .modifier(HeroHeight(grows: typeSize.isAccessibilitySize))
    .clipped()
    .environment(\.colorScheme, .dark)
  }

  // MARK: - Backdrop

  private var fill: Color {
    PlaceHeroColor.hex(brief.photo.dominantColor).map { Color(hex: $0) } ?? .lociObsidian
  }

  @ViewBuilder private var backdrop: some View {
    if brief.hasPhoto, let url = URL(string: brief.photo.blurredURL) {
      fill.overlay {
        AsyncImage(url: url, transaction: Transaction(animation: reduceMotion ? nil : .easeOut(duration: 0.32))) { phase in
          if let image = phase.image {
            image.resizable().scaledToFill().transition(.opacity)
          }
        }
      }
      .clipped()
      .accessibilityHidden(true)
    } else {
      // No photo: obsidian with the contour grid, never a stock city.
      Color.lociObsidian.overlay { ContourGrid() }.accessibilityHidden(true)
    }
  }

  // MARK: - Content

  private var content: some View {
    VStack(alignment: .leading, spacing: 10) {
      Spacer(minLength: 0)
      // Large text stacks the temperature under the name instead of squeezing both.
      let layout =
        typeSize.isAccessibilitySize
        ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12)) : AnyLayout(HStackLayout(alignment: .bottom, spacing: 12))
      layout {
        VStack(alignment: .leading, spacing: 6) {
          title
          Text(subline).font(.lociBody(15)).foregroundStyle(Color.lociOnObsidian.opacity(0.9)).fixedSize(horizontal: false, vertical: true)
          // Decorative (VoiceOver skips it): capped so it never breaks mid-number.
          Text(PlaceHeroMath.coordinates(latitude: brief.city.latitude, longitude: brief.city.longitude))
            .font(.lociCoord(10)).tracking(1.2).foregroundStyle(Color.lociOnObsidian.opacity(0.6))
            .lineLimit(1).dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .accessibilityHidden(true)
        }
        if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
        if let current = model.current(at: now) { currentBlock(current) }
      }
      credits
    }
    .foregroundStyle(Color.lociOnObsidian)
  }

  @ViewBuilder private var title: some View {
    let text = PlaceHeroMath.titleText(name)
    Group {
      if PlaceHeroMath.fitsTitleFont(name) {
        Text(text).font(.lociPlaceTitle(64)).tracking(0.5)
      } else {
        Text(text).font(.custom("Outfit", size: 48, relativeTo: .largeTitle).weight(.bold))
      }
    }
    .lineLimit(2)
    .minimumScaleFactor(0.5)
    .accessibilityLabel(name)
    .accessibilityAddTraits(.isHeader)
  }

  /// "Lisbon District, Portugal · 16 Dec · 16:40", each part only when known.
  private var subline: String {
    let place = brief.place
    let region = [place.region == name ? "" : place.region, place.countryName].filter { !$0.isEmpty }.joined(separator: ", ")
    let time = PlaceHeroMath.localTime(now, zone: zone)
    return [region, PlaceHeroMath.dateLabel(now, zone: zone), time].filter { !$0.isEmpty }.joined(separator: " · ")
  }

  private func currentBlock(_ current: Loci_Localcontext_CurrentConditions) -> some View {
    VStack(alignment: typeSize.isAccessibilitySize ? .leading : .trailing, spacing: 2) {
      HStack(alignment: .firstTextBaseline, spacing: 6) {
        Image(systemName: WeatherSymbol.name(for: current.condition)).font(.title2).accessibilityHidden(true)
        Text("\(Int(current.tempC.rounded()))°").font(.custom("Outfit", size: 44, relativeTo: .largeTitle).weight(.light))
          .monospacedDigit().lineLimit(1).fixedSize()
      }
      .dynamicTypeSize(...DynamicTypeSize.accessibility2)
      Text(current.condition).font(.lociCaption(12)).foregroundStyle(Color.lociOnObsidian.opacity(0.8))
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("Now \(Int(current.tempC.rounded())) degrees, \(current.condition)")
  }

  // MARK: - Credits

  /// The photo's author and licence, and the weather provider's mark: both
  /// are required by their terms.
  private var credits: some View {
    let layout =
      typeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(alignment: .center, spacing: 12))
    return layout {
      if brief.hasPhoto, !brief.photo.author.isEmpty {
        let credit = PlaceHeroMath.photoCredit(author: brief.photo.author, licence: brief.photo.licence, modified: brief.photo.modified)
        if let url = URL(string: brief.photo.sourceURL) {
          Link(destination: url) { Text(credit).underline() }
        } else {
          Text(credit)
        }
      }
      if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
      if PlaceHeroMath.heroSaysEstimated(brief) { Text("Estimated weather") }
      attribution
    }
    .font(.lociCaption(11))
    .foregroundStyle(Color.lociOnObsidian.opacity(0.75))
    .multilineTextAlignment(.leading)
    .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
  }

  @ViewBuilder private var attribution: some View {
    let mark = brief.attribution
    let label = Group {
      if let logo = URL(string: mark.logoDarkURL), !mark.logoDarkURL.isEmpty {
        AsyncImage(url: logo) { image in
          image.resizable().scaledToFit()
        } placeholder: {
          Text(mark.serviceName)
        }
        .frame(height: 14)
        .accessibilityLabel(mark.serviceName.isEmpty ? "Weather provider" : mark.serviceName)
      } else if !mark.serviceName.isEmpty {
        Text(mark.serviceName)
      }
    }
    if let legal = URL(string: mark.legalURL), !mark.legalURL.isEmpty {
      Link(destination: legal) { label }
    } else {
      label
    }
  }
}

/// 44% of the screen, 320–520 points. With large text the hero grows to fit
/// instead, so nothing is cut off.
private struct HeroHeight: ViewModifier {
  let grows: Bool

  func body(content: Content) -> some View {
    if grows {
      content.frame(minHeight: 460)
    } else {
      content.containerRelativeFrame(.vertical) { height, _ in min(max(height * 0.44, 320), 520) }
    }
  }
}

/// `#RRGGBB` from the server, or nil for anything else.
nonisolated enum PlaceHeroColor {
  static func hex(_ value: String) -> UInt32? {
    guard value.count == 7, value.hasPrefix("#") else { return nil }
    return UInt32(value.dropFirst(), radix: 16)
  }
}

/// The map's contour grid, for a hero with no photo.
private struct ContourGrid: View {
  var body: some View {
    Canvas { context, size in
      let step: CGFloat = 40
      var path = Path()
      stride(from: 0, through: size.width, by: step).forEach { x in
        path.move(to: CGPoint(x: x, y: 0))
        path.addLine(to: CGPoint(x: x, y: size.height))
      }
      stride(from: 0, through: size.height, by: step).forEach { y in
        path.move(to: CGPoint(x: 0, y: y))
        path.addLine(to: CGPoint(x: size.width, y: y))
      }
      context.stroke(path, with: .color(Color.lociOnObsidian.opacity(0.06)), lineWidth: 1)
    }
  }
}

/// "See where you are": with no place, the hero asks instead of guessing.
struct PlaceLocateBand: View {
  let busy: Bool
  let locate: () -> Void

  var body: some View {
    HStack(spacing: 12) {
      Image(systemName: "location").foregroundStyle(Color.lociForest).accessibilityHidden(true)
      Text("See the weather and places where you are.").font(.lociBody(15)).foregroundStyle(Color.lociInk)
      Spacer(minLength: 0)
      Button(action: locate) {
        if busy { ProgressView() } else { Text("Use my location") }
      }
      .buttonStyle(.bordered).tint(.lociForest).disabled(busy)
    }
    .lociCard(padding: 12)
  }
}
