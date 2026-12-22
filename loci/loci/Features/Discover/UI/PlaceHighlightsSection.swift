import CoreLocation
import LociConnectProto
import SwiftUI

/// "Worth seeing" (web: PlaceHighlights): one large and four small credited
/// pictures of the place's top sights, hidden with fewer than three. A tap opens
/// the place. Distance and bearing only when the hero is about where the
/// traveller stands.
struct PlaceHighlightsSection: View {
  let city: String
  let highlights: [Loci_Localcontext_PlaceHighlight]
  let from: CLLocationCoordinate2D?

  private static let shown = 5

  var body: some View {
    let list = Array(highlights.filter { !$0.name.isEmpty }.prefix(Self.shown))
    if list.count >= 3, let first = list.first {
      VStack(alignment: .leading, spacing: 12) {
        Text("Worth seeing in \(city)").placeSectionTitle()
        HighlightTile(highlight: first, from: from, large: true)
        let column = GridItem(.flexible(), spacing: 12, alignment: .top)
        LazyVGrid(columns: [column, column], spacing: 16) {
          ForEach(list.dropFirst(), id: \.poiID) { HighlightTile(highlight: $0, from: from, large: false) }
        }
      }
    }
  }
}

private struct HighlightTile: View {
  let highlight: Loci_Localcontext_PlaceHighlight
  let from: CLLocationCoordinate2D?
  let large: Bool

  private var meta: String {
    var parts = [highlight.category.replacingOccurrences(of: "_", with: " ")]
    if let from {
      let (lat, lon) = (highlight.latitude, highlight.longitude)
      parts.append(PlaceHeroMath.bearingLabel(fromLatitude: from.latitude, longitude: from.longitude, toLatitude: lat, longitude: lon))
    }
    return parts.filter { !$0.isEmpty }.joined(separator: " · ")
  }

  var body: some View {
    // The credit is its own link, so it stays outside the one to the place.
    VStack(alignment: .leading, spacing: 4) {
      NavigationLink(value: AppRoute.place(id: highlight.poiID, name: highlight.name)) {
        VStack(alignment: .leading, spacing: 4) {
          picture
          Text(highlight.name).font(large ? .lociHeadline(17) : .lociBody(15)).foregroundStyle(Color.lociInk)
            .lineLimit(2).multilineTextAlignment(.leading)
          if !meta.isEmpty { Text(meta).lociCoordStyle(9) }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
      }
      .buttonStyle(.plain)
      credit
    }
  }

  @ViewBuilder private var credit: some View {
    if !highlight.imageAuthor.isEmpty {
      let credit = "Photo: \(highlight.imageAuthor)\(highlight.imageLicence.isEmpty ? "" : ", \(highlight.imageLicence)")"
      if let url = URL(string: highlight.imageSourceURL), !highlight.imageSourceURL.isEmpty {
        Link(credit, destination: url).font(.lociCaption(10)).foregroundStyle(Color.lociMutedInk).lineLimit(1)
      } else {
        Text(credit).font(.lociCaption(10)).foregroundStyle(Color.lociMutedInk).lineLimit(1)
      }
    }
  }

  private var picture: some View {
    let url = URL(string: PlaceHeroMath.commonsThumb(highlight.imageURL, width: large ? 960 : 500))
    return Color.lociMuted
      .aspectRatio(large ? 16 / 10 : 4 / 3, contentMode: .fit)
      .overlay {
        if !highlight.imageURL.isEmpty, let url {
          AsyncImage(url: url) { $0.resizable().scaledToFill() } placeholder: { Color.lociMuted }
        }
      }
      .clipShape(RoundedRectangle(cornerRadius: LociTheme.cornerRadius, style: .continuous))
      .accessibilityHidden(true)
  }
}
