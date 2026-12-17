import LociConnectProto
import SwiftUI

/// "The days ahead" (web: ForecastRow): one row per day, each a lantern
/// low-to-high bar on a scale the whole week shares, a dot on today's bar for
/// the temperature now, a holo rain tick from 20%, and one best day whose
/// "Plan" fills the search box.
struct ForecastRow: View {
  let model: PlaceBriefModel
  let brief: Loci_Localcontext_PlaceBrief
  let now: Date
  /// "A day in Lisbon on Wednesday 23", into the composer.
  let plan: (String) -> Void

  @Environment(\.dynamicTypeSize) private var typeSize

  private var zone: String { brief.city.timeZone }
  private var days: [Loci_Localcontext_ForecastDay] { Array(PlaceHeroMath.daysFromToday(brief.daily, now: now, zone: zone).prefix(10)) }

  var body: some View {
    let days = days
    let current = model.current(at: now)
    if days.count >= 2, let scale = PlaceHeroMath.scale(days, current: current?.tempC) {
      let today = PlaceHeroMath.todayIndex(days, now: now, zone: zone)
      let best = PlaceHeroMath.bestDayIndex(days, now: now, zone: zone)
      VStack(alignment: .leading, spacing: 10) {
        HStack(spacing: 8) {
          Text("The days ahead").placeSectionTitle()
          if brief.weatherIsEstimated { Text("estimated").font(.lociCoord(10)).foregroundStyle(Color.lociMutedInk) }
        }
        ForEach(Array(days.enumerated()), id: \.offset) { index, day in
          row(day, scale: scale, isToday: index == today, now: index == today ? current?.tempC : nil, isBest: index == best)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .lociCard()
    }
  }

  @ViewBuilder
  private func row(_ day: Loci_Localcontext_ForecastDay, scale: PlaceHeroMath.Scale, isToday: Bool, now: Double?, isBest: Bool) -> some View {
    let label = isToday ? String(localized: "Today") : PlaceHeroMath.dayLabel(day, zone: zone)
    let rain = PlaceHeroMath.rainTick(day.precipProb)
    VStack(alignment: .leading, spacing: 6) {
      if typeSize.isAccessibilitySize {
        // Large text: the numbers above a full-width bar, never squeezed beside it.
        HStack {
          Text(label).font(.lociBody())
          Spacer()
          Text("\(Int(day.lowC.rounded()))° – \(Int(day.highC.rounded()))°").font(.lociBody()).monospacedDigit()
        }
        RangeBar(day: day, scale: scale, now: now).frame(height: 8)
        if let rain { Text("\(rain)% rain").font(.lociCaption()).foregroundStyle(Color.lociHolo) }
      } else {
        HStack(spacing: 10) {
          Text(label).font(.lociBody(15)).frame(width: 52, alignment: .leading)
          Text("\(Int(day.lowC.rounded()))°").font(.lociBody(14)).foregroundStyle(Color.lociMutedInk).monospacedDigit()
            .frame(width: 32, alignment: .trailing)
          RangeBar(day: day, scale: scale, now: now).frame(height: 6)
          Text("\(Int(day.highC.rounded()))°").font(.lociBody(14)).monospacedDigit().frame(width: 32, alignment: .leading)
          RainTick(percent: rain).frame(width: 44, alignment: .leading)
        }
      }
    }
    .foregroundStyle(Color.lociInk)
    .padding(.vertical, 4)
    // The highlight reaches past the row, so its columns stay in line with the others.
    .background { if isBest { RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.lociSage).padding(.horizontal, -8) } }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(spoken(day, label: isToday ? label : PlaceHeroMath.dayName(day, zone: zone), now: now, rain: rain))
    if isBest {
      let name = PlaceHeroMath.dayName(day, zone: zone)
      Button {
        plan("A day in \(brief.city.name) on \(name)")
      } label: {
        Label("Plan \(name)", systemImage: "arrow.right").labelStyle(TrailingIconLabel()).font(.lociHeadline(15))
      }
      .buttonStyle(.plain)
      .foregroundStyle(Color.lociCoral)
      .frame(minHeight: LociTheme.minTapTarget)
      .accessibilityHint("Fills the search box")
    }
  }

  private func spoken(_ day: Loci_Localcontext_ForecastDay, label: String, now: Double?, rain: Int?) -> String {
    var parts = [label, "low \(Int(day.lowC.rounded()))°, high \(Int(day.highC.rounded()))°"]
    if let now { parts.append("now \(Int(now.rounded()))°") }
    if !day.condition.isEmpty { parts.append(day.condition) }
    if let rain { parts.append("\(rain)% chance of rain") }
    return parts.joined(separator: ", ")
  }
}

extension Text {
  /// A place section's heading: Space Mono capitals in the accent, as on web.
  func placeSectionTitle() -> some View {
    font(.lociCoord(11)).textCase(.uppercase).tracking(1.2).foregroundStyle(Color.lociForest).accessibilityAddTraits(.isHeader)
  }
}

/// A day's low-to-high bar on the shared scale, with today's dot.
private struct RangeBar: View {
  let day: Loci_Localcontext_ForecastDay
  let scale: PlaceHeroMath.Scale
  let now: Double?

  var body: some View {
    GeometryReader { geometry in
      let width = geometry.size.width
      let bar = PlaceHeroMath.bar(day, on: scale)
      ZStack(alignment: .leading) {
        // Both capsules keep the row's height: today's dot must not thicken the bar.
        Capsule().fill(Color.lociMuted).frame(height: geometry.size.height)
        Capsule().fill(Color.lociLantern).frame(width: width * bar.width / 100, height: geometry.size.height).offset(x: width * bar.left / 100)
        if let now {
          let x = width * PlaceHeroMath.position(now, on: scale) / 100
          Circle().fill(Color.lociInk).overlay(Circle().stroke(Color.lociCard, lineWidth: 2))
            .frame(width: geometry.size.height + 6, height: geometry.size.height + 6)
            .offset(x: x - (geometry.size.height + 6) / 2)
        }
      }
      .frame(maxHeight: .infinity)
    }
    .accessibilityHidden(true)
  }
}

/// Rain from 20%: a holo tick as tall as the chance, and the number.
private struct RainTick: View {
  let percent: Int?

  var body: some View {
    if let percent {
      HStack(alignment: .bottom, spacing: 3) {
        Capsule().fill(Color.lociHolo).frame(width: 3, height: max(4, CGFloat(percent) / 100 * 14))
        Text("\(percent)%").font(.lociCoord(9)).foregroundStyle(Color.lociHolo).monospacedDigit()
      }
      .frame(height: 14, alignment: .bottom)
    } else {
      Color.clear.frame(height: 14)
    }
  }
}

/// Title, then the icon: "Plan Wednesday 23 →".
private struct TrailingIconLabel: LabelStyle {
  func makeBody(configuration: Configuration) -> some View {
    HStack(spacing: 4) {
      configuration.title
      configuration.icon.imageScale(.small)
    }
  }
}
