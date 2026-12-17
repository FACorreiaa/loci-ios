import Connect
import CoreLocation
import LociConnectProto
import SwiftUI

/// Where the traveller is standing (web: HereNowBand). Loads only when location
/// is already authorised — Discover never raises the permission prompt; Nearby does.
@MainActor @Observable
final class HereBriefModel {
  typealias GoScoreFetch = @Sendable (Double, Double) async throws -> (score: Loci_Localcontext_GoScore, cityName: String)?

  var brief: Loci_Localcontext_HereBrief?
  /// "Should I go?" for the same spot (web: GoScoreCard); nil until scored.
  var goScore: GoScoreModel?
  var goScoreCity = ""
  private let fetchGoScore: GoScoreFetch

  init(fetchGoScore: @escaping GoScoreFetch = LocalContextAPI.goScore) {
    self.fetchGoScore = fetchGoScore
  }

  var placeName: String {
    guard let place = brief?.place else { return "" }
    return place.locality.isEmpty ? place.region : place.locality
  }

  var hasAnything: Bool { hasAnything(weather: true) }

  /// Without weather (the place hero already shows it), only alerts and news count.
  func hasAnything(weather: Bool) -> Bool {
    guard let b = brief else { return false }
    return !((!weather || b.weather.isEmpty) && b.alerts.isEmpty && b.local.isEmpty && b.disruption.isEmpty && b.whatsOn.isEmpty)
  }

  func load() async {
    // Shared with the place hero, which loads at the same moment.
    guard let coord = await SharedFix.shared.coordinate() else { return }
    var req = Loci_Localcontext_GetHereBriefRequest()
    req.latitude = (coord.latitude * 100).rounded() / 100
    req.longitude = (coord.longitude * 100).rounded() / 100
    async let scored = loadGoScore(latitude: req.latitude, longitude: req.longitude)
    let res = await SettingsClients.localContext.getHereBrief(request: req, headers: [:])
    if let message = res.message { brief = message }
    await scored
  }

  /// A failure leaves the card out; the brief does not depend on it.
  func loadGoScore(latitude: Double, longitude: Double) async {
    guard let result = try? await fetchGoScore(latitude, longitude) else { return }
    goScore = GoScoreModel(result.score)
    goScoreCity = result.cityName
  }
}

struct HereBriefSection: View {
  let model: HereBriefModel
  /// Off when the place hero is about where the traveller stands: the
  /// weather is said once, there. Alerts stay.
  var weather = true
  @Environment(\.openURL) private var openURL

  var body: some View {
    if model.hasAnything(weather: weather), let brief = model.brief {
      VStack(alignment: .leading, spacing: 16) {
        Text(model.placeName.isEmpty ? "Here now" : "Here now · \(model.placeName)")
          .font(.lociHeadline())
          .foregroundStyle(Color.lociInk)
          .accessibilityAddTraits(.isHeader)
        today(brief)
        if let goScore = model.goScore { GoScoreCard(model: goScore, cityName: model.goScoreCity) }
        list("Around you", brief.local)
        list("Getting around", brief.disruption)
        list("What's on", brief.whatsOn)
        if brief.stale {
          Text("Some sources delayed").font(.lociCaption(11)).foregroundStyle(Color.lociMutedInk)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .lociCard()
    }
  }

  @ViewBuilder private func today(_ brief: Loci_Localcontext_HereBrief) -> some View {
    if weather, let t = brief.weather.first {
      HStack(alignment: .firstTextBaseline, spacing: 8) {
        Text("\(Int(t.highC.rounded()))° / \(Int(t.lowC.rounded()))°").font(.lociBody()).monospacedDigit().foregroundStyle(Color.lociInk)
        Text(brief.weatherIsEstimated ? "\(t.condition) · estimated" : t.condition)
          .font(.lociCaption(13)).foregroundStyle(Color.lociMutedInk)
      }
    }
    ForEach(Array(brief.alerts.prefix(3)), id: \.self) { alert in
      // Severe reads from the shape as well as the colour.
      let severe = alert.severity >= 0.6
      Label(alert.title, systemImage: severe ? "exclamationmark.octagon.fill" : "exclamationmark.triangle")
        .font(.lociCaption(13))
        .foregroundStyle(severe ? Color.lociDestructive : Color.lociInk)
    }
  }

  @ViewBuilder private func list(_ title: String, _ items: [Loci_Localcontext_NewsTickerItem]) -> some View {
    if !items.isEmpty {
      VStack(alignment: .leading, spacing: 8) {
        Text(title).lociCoordStyle().accessibilityAddTraits(.isHeader)
        ForEach(items.prefix(3), id: \.id) { item in
          Button {
            if let url = URL(string: item.url) { openURL(url) }
          } label: {
            VStack(alignment: .leading, spacing: 2) {
              Text(item.title).font(.lociBody()).foregroundStyle(Color.lociInk).lineLimit(2).multilineTextAlignment(.leading)
              Text(item.source).font(.lociCaption(11)).foregroundStyle(Color.lociMutedInk)
            }
          }
          .buttonStyle(.plain)
          .accessibilityRemoveTraits(.isButton)
          .accessibilityAddTraits(.isLink)
        }
      }
    }
  }
}
