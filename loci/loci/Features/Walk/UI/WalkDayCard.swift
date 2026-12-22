import LociConnectProto
import SwiftUI

/// What the card of a leftovers walk says of the city, and of the trip once the walk is over.
nonisolated struct LeftoverCard: Equatable, Sendable {
  var count: String
  /// The close of the city's walk; nil while it runs.
  var endTitle: String?
  /// Where else stops are left.
  var next: LeftoverCity?
  /// The trip's stamp, once every stop of it is done.
  var stamp: String?
}

extension LeftoverCard {
  /// Without `offersMore` the close names no other city and shows no stamp.
  @MainActor init(walk: LeftoverWalk, walkIsOver: Bool, trip: Loci_Trip_TripDraft, now: Date, timeZone: TimeZone, offersMore: Bool) {
    let end = walk.end(walkIsOver: walkIsOver)
    let progress = TripProgress(trip, statusOf: walk.status)
    count = TripProgressCopy.left(walk.leftCount)
    endTitle = end?.title
    next = offersMore ? end?.next : nil
    stamp = offersMore && walkIsOver && progress.everyStop ? TripProgressText.stamp(trip, progress, now: now, timeZone: timeZone)?.text : nil
  }
}

/// The card under the map: where you're walking to, where you are, or the
/// day's tally. A trip walk's Fix my day chips sit above the controls while it runs.
struct WalkDayCard<Chips: View>: View {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  let walk: StopWalk
  let withoutLocation: Int
  /// True while the first fix and route are being fetched.
  let isStarting: Bool
  let onStart: () -> Void
  let onEnd: () -> Void
  /// Set on a leftovers walk.
  var leftovers: LeftoverCard?
  /// Picks up in the next city with stops left.
  var onNext: ((LeftoverCity) -> Void)?
  @ViewBuilder let chips: () -> Chips

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      if walk.phase == .walking || walk.phase == .arrived { chips() }
      switch walk.phase {
      case .idle where isStarting:
        HStack {
          ProgressView()
          Text("Finding your way…").foregroundStyle(Color.lociMutedInk)
        }
      case .idle:
        // Ended from elsewhere (another walk started, or a failed start):
        // say so and let the person start again, never restart on their behalf.
        HStack {
          Text("Not walking").font(.lociHeadline(16)).foregroundStyle(Color.lociInk)
          Spacer()
          Button("Start walking", systemImage: "figure.walk", action: onStart)
            .buttonStyle(.borderedProminent).tint(.lociForest)
        }
      case .walking:
        walking
      case .arrived:
        arrived
      case .done:
        done
      }
      if withoutLocation > 0, walk.phase != .done {
        Text(WalkDay.skippingNote(withoutLocation))
          .font(.lociCaption()).foregroundStyle(Color.lociMutedInk)
      }
    }
    .padding(16)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Color.lociPaper, in: .rect(cornerRadius: 20))
    .shadow(color: .black.opacity(0.12), radius: 12, y: 4)
    .padding(.horizontal, 12)
    .animation(reduceMotion ? LociTheme.reducedFade : LociTheme.selectionSettle, value: walk.phase)
  }

  private var stopName: String { walk.stops.indices.contains(walk.index) ? walk.stops[walk.index].name : "" }

  private var walking: some View {
    HStack(spacing: 12) {
      VStack(alignment: .leading, spacing: 3) {
        Text("→ \(walk.progressText) · \(stopName)").font(.lociHeadline(16)).foregroundStyle(Color.lociInk).lineLimit(1)
        Text(walkingDetail).lociCoordStyle(10).contentTransition(.numericText())
        if walk.navigator.isStraightLine {
          Text("No walking route — straight line").font(.lociCaption()).foregroundStyle(Color.lociMutedInk)
        }
      }
      Spacer()
      Button("End", systemImage: "xmark", action: onEnd).buttonStyle(.bordered).tint(.lociCoral)
    }
  }

  private var walkingDetail: String {
    let nav = walk.navigator
    guard nav.leg != nil else { return "Finding a walking route…" }
    return [
      NearbyWalkAttributes.ContentState.format(meters: nav.remainingMeters),
      NearbyWalkAttributes.ContentState.format(eta: nav.eta),
      walk.tracker.deniedByUser ? nil : walk.tracker.stepsText,
    ]
    .compactMap { $0 }
    .joined(separator: " · ")
  }

  @ViewBuilder private var arrived: some View {
    if walk.isOffered(walk.index) { offer } else { arrivedAndNext }
  }

  /// A trip walk reached its stop: only the traveller ticks it.
  private var offer: some View {
    VStack(alignment: .leading, spacing: 10) {
      Label("You're at \(stopName). Done?", systemImage: "flag.checkered")
        .font(.lociHeadline(16)).foregroundStyle(Color.lociForest)
      HStack {
        Button("Done", systemImage: "checkmark") {
          if walk.stops.indices.contains(walk.index) { RatePrompter.shared.markDue(poiID: walk.stops[walk.index].poi.id) }
          Task { await walk.answer(done: true) }
        }
        .buttonStyle(.borderedProminent).tint(.lociForest)
        .accessibilityIdentifier("walk-offer-done")
        Button("Not yet") { Task { await walk.answer(done: false) } }
          .buttonStyle(.bordered)
          .accessibilityIdentifier("walk-offer-not-yet")
      }
    }
  }

  private var arrivedAndNext: some View {
    VStack(alignment: .leading, spacing: 10) {
      Label("You're at \(stopName) (\(walk.progressText))", systemImage: "flag.checkered")
        .font(.lociHeadline(16)).foregroundStyle(Color.lociForest)
      if let next = walk.upcoming {
        Text("Next: \(walk.stops[next].name)\(nextTime)").lociCoordStyle(10).lineLimit(2)
        HStack {
          Button("Walk to next", systemImage: "figure.walk") {
            // Leaving is when to ask how the stop was.
            if walk.stops.indices.contains(walk.index) { RatePrompter.shared.markDue(poiID: walk.stops[walk.index].poi.id) }
            Task { await walk.walkToNext() }
          }
            .buttonStyle(.borderedProminent).tint(.lociForest)
            .disabled(walk.navigator.leg == nil)
          Button(leftovers == nil ? "Skip" : TripProgressCopy.notNow) { Task { await walk.skip() } }.buttonStyle(.bordered)
        }
      }
    }
  }

  private var nextTime: String {
    walk.navigator.leg == nil ? "" : " · " + NearbyWalkAttributes.ContentState.format(eta: walk.navigator.eta)
  }

  private var done: some View {
    let summary = walk.summary
    let tally = [
      String(AttributedString(localized: "^[\(summary.visited) stop](inflect: true)").characters)
        + (summary.skipped > 0 ? " (\(summary.skipped) skipped)" : ""),
      NearbyWalkAttributes.ContentState.format(meters: summary.meters),
      walk.tracker.deniedByUser ? nil : walk.tracker.stepsText,
    ]
    .compactMap { $0 }
    .joined(separator: " · ")
    return VStack(alignment: .leading, spacing: 10) {
      HStack {
        VStack(alignment: .leading, spacing: 3) {
          Text(leftovers?.endTitle ?? "Day walked").font(.lociHeadline(18)).foregroundStyle(Color.lociInk)
          Text(tally).lociCoordStyle(10)
        }
        Spacer()
        Button("Done", action: onEnd).buttonStyle(.borderedProminent).tint(.lociForest)
      }
      if let next = leftovers?.next {
        LeftoverNextButton(city: next) { onNext?(next) }
      } else if let stamp = leftovers?.stamp {
        TripStampLine(text: stamp)
      }
    }
  }
}

extension WalkDayCard where Chips == EmptyView {
  /// A card with no chips: a walk of an itinerary search, or one opened from the editor.
  init(walk: StopWalk, withoutLocation: Int, isStarting: Bool, onStart: @escaping () -> Void, onEnd: @escaping () -> Void) {
    self.init(walk: walk, withoutLocation: withoutLocation, isStarting: isStarting, onStart: onStart, onEnd: onEnd) { EmptyView() }
  }
}
