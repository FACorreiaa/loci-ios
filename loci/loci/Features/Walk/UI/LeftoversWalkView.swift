import CoreLocation
import SwiftUI

/// "Pick up where you left off": the stops left in one city, walked as a day is.
/// It orders them once as it opens, then hands them to `WalkDayView`.
///
/// `returnsOnly` goes back to the running walk, whatever screen started it. `refresh` reads the
/// trip again before the stops are picked. `progressOn` is the switch, read live: off, a walk
/// under way can be finished or ended, but no other is opened.
struct LeftoversWalkView: View {
  /// What the screen does as it appears.
  enum Opening: Equatable { case back, open, dismiss }

  private let city: String?
  private let store: LiveDayStore
  private let progressOn: @MainActor () -> Bool
  private let stopWalk: StopWalk
  private let returnsOnly: Bool
  private let refresh: (() async -> Void)?
  @State private var walk: LeftoverWalk
  /// `.task` runs again on every appear; the walk opens once per push.
  @State private var didOpen = false
  @Environment(\.dismiss) private var dismiss

  init(
    store: LiveDayStore,
    city: String?,
    fix: @escaping @Sendable () async -> CLLocationCoordinate2D?,
    progressOn: @escaping @MainActor () -> Bool,
    accountID: @escaping () -> String = { AuthSessionManager.shared.currentUserID ?? "" },
    stopWalk: StopWalk = .shared,
    returnsOnly: Bool = false,
    refresh: (() async -> Void)? = nil
  ) {
    self.city = city
    self.store = store
    self.progressOn = progressOn
    self.stopWalk = stopWalk
    self.returnsOnly = returnsOnly
    self.refresh = refresh
    _walk = State(initialValue: LeftoverWalk(store: store, fix: fix, accountID: accountID))
  }

  var body: some View {
    Group {
      switch walk.phase {
      case .ordering:
        page {
          ProgressView(TripProgressCopy.ordering)
            .font(.lociCaption(13)).tint(Color.lociMutedInk)
            .accessibilityIdentifier("left-ordering")
        }
      case .nothingLeft:
        page { LociEmptyState(title: TripProgressCopy.nothingLeft, mascot: .success) }
      case .ready(let day) where walk.isUnwalkable:
        unwalkable(day)
      case .ready(let day):
        // Another city is another walk.
        WalkDayView(
          day: day,
          ticks: walk.ticks,
          leftovers: walk,
          onCity: progressOn() ? { open($0) } : nil,
          from: walk.startFix,
          walk: stopWalk
        )
        .id(day.id)
      }
    }
    .navigationBarTitleDisplayMode(.inline)
    .task {
      guard !didOpen else { return }
      didOpen = true
      let running = LeftoverWalk.underWay(on: stopWalk, store: store, city: city, returnsOnly: returnsOnly)
      switch Self.opening(underWay: running != nil, returnsOnly: returnsOnly, progressOn: progressOn()) {
      case .back:
        guard let running else { return }
        walk = running
        await running.catchUp(with: store)
      case .open: await walk.show(city: city, on: stopWalk, refresh: refresh)
      // The walk ended between the tap and here, and no new one may take its place.
      case .dismiss: dismiss()
      }
    }
  }

  static func opening(underWay isUnderWay: Bool, returnsOnly: Bool, progressOn: Bool) -> Opening {
    if isUnderWay { return .back }
    return returnsOnly || !progressOn ? .dismiss : .open
  }

  /// No stop left in the city has a position, so there is no walk to start.
  private func unwalkable(_ day: WalkDay) -> some View {
    page {
      LociEmptyState(title: TripProgressCopy.doneForNow(walk.cityName), message: WalkDay.skippingNote(day.withoutLocation)) {
        if progressOn(), let next = walk.end(walkIsOver: true)?.next {
          LeftoverNextButton(city: next) { open(next.key) }
        }
      }
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("left-unwalkable")
    }
    .navigationTitle(day.title)
  }

  private func page(@ViewBuilder _ content: () -> some View) -> some View {
    content()
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(Color.lociPaper.ignoresSafeArea())
  }

  private func open(_ key: String) {
    guard progressOn(), key != walk.cityKey else { return }
    Task { await walk.show(city: key, on: stopWalk) }
  }
}

/// "3 left in Porto": on to the next city with stops left.
struct LeftoverNextButton: View {
  let city: LeftoverCity
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      // `bordered` adds 14 to the height.
      Text(TripProgressCopy.leftIn(city.count, city.name)).frame(minHeight: LociTheme.minTapTarget - 14)
    }
    .buttonStyle(.bordered).tint(.lociPrimary)
    .accessibilityIdentifier("left-next")
  }
}

/// The cities with stops left, over the map: "Lisbon 4". Drawn as `LiveDaySwitcher` is.
struct LeftoverCitySwitcher: View {
  let cities: [LeftoverCity]
  let selectedKey: String?
  let onSelect: (String) -> Void

  var body: some View {
    ViewThatFits(in: .horizontal) {
      chips
      ScrollView(.horizontal) { chips }.scrollIndicators(.hidden)
    }
    .background(Color.lociPaper, in: Capsule())
    .overlay { Capsule().strokeBorder(Color.lociBorder) }
    .clipShape(Capsule())
    // Over the map: it grows with the text, up to a point.
    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    .accessibilityElement(children: .contain)
    .accessibilityLabel("Cities with stops left")
  }

  private var chips: some View {
    HStack(spacing: 4) {
      ForEach(cities) { city in
        let isSelected = city.key == selectedKey
        Button {
          onSelect(city.key)
        } label: {
          Text(verbatim: "\(city.name) \(city.count)")
            .font(.lociCaption(13).weight(.semibold)).monospacedDigit().lineLimit(1)
            .foregroundStyle(isSelected ? Color.lociPaper : Color.lociInk)
            .padding(.horizontal, 14)
            .frame(minHeight: LociTheme.minTapTarget - 6)
            .background { if isSelected { Capsule().fill(Color.lociInk) } }
            // The capsule's own edge counts as the button's.
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: "\(city.name), \(TripProgressCopy.left(city.count))"))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("left-city-\(city.key)")
      }
    }
    .padding(.horizontal, 3)
  }
}
