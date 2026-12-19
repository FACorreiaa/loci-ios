import LociConnectProto
import SwiftUI

/// "What {city} eats" (web: LocalFoods): the city's dishes from the server's
/// cache, signature first, as a typographic list. A city nobody has asked
/// about yet shows a button instead, because writing it up costs a model call.
struct LocalFoodsSection: View {
  enum Phase: Equatable {
    case loading
    case dishes([Loci_Gastronomy_Dish])
    /// Not written yet: the button asks for it.
    case notCached
    case asking
    /// Failed, or nothing to show: the section stays out.
    case hidden
  }

  typealias Fetch = @Sendable (_ city: String, _ cachedOnly: Bool) async throws -> Loci_Gastronomy_CityGastronomy

  let city: String
  var fetch: Fetch = { try await GastronomyAPI.city(named: $0, cachedOnly: $1) }
  /// Starts here instead of loading: previews and screenshots.
  var initial: Phase?

  @State private var phase: Phase = .loading

  private static let shown = 6

  var body: some View {
    Group {
      switch phase {
      case .loading, .hidden:
        EmptyView()
      case .dishes(let dishes):
        list(dishes)
      case .notCached, .asking:
        Button {
          Task { await ask() }
        } label: {
          HStack(spacing: 6) {
            Text("See what \(city) eats")
            if phase == .asking { ProgressView().controlSize(.small) } else { Image(systemName: "arrow.right").imageScale(.small) }
          }
          .font(.lociHeadline(15))
          .frame(minHeight: LociTheme.minTapTarget)
        }
        .buttonStyle(.plain)
        .foregroundStyle(Color.lociCoral)
        .disabled(phase == .asking)
      }
    }
    .task(id: city) {
      if let initial {
        phase = initial
        return
      }
      await load()
    }
  }

  private func list(_ dishes: [Loci_Gastronomy_Dish]) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("What \(city) eats").placeSectionTitle()
      ForEach(Array(dishes.enumerated()), id: \.offset) { _, dish in
        VStack(alignment: .leading, spacing: 2) {
          HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(dish.name).font(.lociHeadline(16)).foregroundStyle(Color.lociInk)
            if !dish.localName.isEmpty, dish.localName != dish.name {
              Text(dish.localName).font(.lociCaption(12)).italic().foregroundStyle(Color.lociMutedInk)
            }
          }
          if !dish.description_p.isEmpty {
            Text(dish.description_p).font(.lociCaption(13)).foregroundStyle(Color.lociMutedInk).lineLimit(2)
          }
        }
        .accessibilityElement(children: .combine)
      }
      NavigationLink(value: AppRoute.gastronomy) {
        Label("Where to eat it", systemImage: "arrow.right").font(.lociHeadline(15))
      }
      .foregroundStyle(Color.lociCoral)
      .frame(minHeight: LociTheme.minTapTarget)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  /// Signature dishes first, then the server's order.
  static func pick(_ dishes: [Loci_Gastronomy_Dish]) -> [Loci_Gastronomy_Dish] {
    Array((dishes.filter(\.isSignature) + dishes.filter { !$0.isSignature }).prefix(shown))
  }

  private func load() async {
    phase = .loading
    do {
      let answer = try await fetch(city, true)
      let dishes = Self.pick(answer.dishes)
      phase = dishes.isEmpty ? .notCached : .dishes(dishes)
    } catch let error as APIError {
      if case .notFound = error { phase = .notCached } else { phase = .hidden }
    } catch {
      phase = .hidden
    }
  }

  private func ask() async {
    phase = .asking
    do {
      let dishes = Self.pick(try await fetch(city, false).dishes)
      phase = dishes.isEmpty ? .hidden : .dishes(dishes)
    } catch {
      phase = .notCached
    }
  }
}
