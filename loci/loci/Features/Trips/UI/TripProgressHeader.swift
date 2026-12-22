import LociConnectProto
import SwiftUI

/// What the trip header says: the count while a trip is under way, the stamp
/// once it is finished, and what it earned its owner.
nonisolated struct TripProgressHeaderModel: Equatable, Sendable {
  /// "7 of 12 seen · last walked 3 Mar". Nil on a finished trip.
  var line: String?
  var stamp: TripStamp?
  var left = 0
  var earned: String?
  /// Something is left, the reader may walk it, and there is a count or a stamp to pick up from.
  /// Or the walk is running, whatever the rest says: this is the only way back to its End.
  var offersPickUp = false

  /// Nothing to draw.
  var isEmpty: Bool { line == nil && stamp == nil && earned == nil && !offersPickUp }

  init(
    trip: Loci_Trip_TripDraft,
    statusOf: (String) -> LiveStopStatus?,
    earned: [Loci_Achievement_AchievementSummary],
    isOwner: Bool,
    progressOn: Bool,
    canPickUp: Bool,
    isPickedUp: Bool = false,
    now: Date,
    timeZone: TimeZone
  ) {
    offersPickUp = isOwner && canPickUp && isPickedUp
    guard progressOn else { return }
    let progress = TripProgress(trip, statusOf: statusOf)
    stamp = TripProgressText.stamp(trip, progress, now: now, timeZone: timeZone)
    line = stamp == nil ? TripProgressText.progressLine(progress, now: now, timeZone: timeZone) : nil
    left = progress.left
    self.earned = isOwner ? TripProgressText.earnedLine(earned) : nil
    if left > 0, line != nil || stamp != nil { offersPickUp = isOwner && canPickUp }
  }
}

/// Under Overview's hero (web: TripProgressLine): how far the trip has been
/// walked or its Finished stamp, the way back into what is left, and what it
/// earned. A section of its own, and no section at all with nothing to say.
///
/// `readsTripProgress` on the list around it asks for what was earned.
struct TripProgressHeader: View {
  private let live: TripOverviewLive
  private let isOwner: Bool

  @Environment(\.dynamicTypeSize) private var typeSize

  init(live: TripOverviewLive, isOwner: Bool) {
    self.live = live
    self.isOwner = isOwner
  }

  private var model: TripProgressHeaderModel {
    TripProgressHeaderModel(
      trip: live.trip(),
      statusOf: live.status,
      earned: live.progress.earned,
      isOwner: isOwner,
      progressOn: live.progressOn(),
      canPickUp: isOwner && live.onPickUp != nil,
      isPickedUp: live.isPickedUp(),
      now: Date(),
      timeZone: .current
    )
  }

  var body: some View {
    let model = model
    if !model.isEmpty {
      Section {
        VStack(alignment: .leading, spacing: 4) {
          if let stamp = model.stamp {
            finished(stamp, offersPickUp: model.offersPickUp)
          } else {
            if let line = model.line { Text(line).lociCoordStyle(10).fixedSize(horizontal: false, vertical: true) }
            if model.offersPickUp { pickUp(TripProgressCopy.pickUp, padding: 14).buttonStyle(.bordered) }
          }
          if let earned = model.earned { earnedLink(earned) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("trip-progress")
      }
      // Far enough in that the section's rounded corners cut no letter.
      .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 0, trailing: 12))
      .listRowBackground(Color.clear)
      .listRowSeparator(.hidden)
    }
  }

  /// One row while it fits. Stacked, the tail stays beside what it leads to.
  @ViewBuilder
  private func finished(_ stamp: TripStamp, offersPickUp: Bool) -> some View {
    if typeSize.isAccessibilitySize {
      VStack(alignment: .leading, spacing: 4) { pieces(stamp, offersPickUp: offersPickUp) }
    } else {
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 12) { pieces(stamp, offersPickUp: offersPickUp) }
        VStack(alignment: .leading, spacing: 0) {
          TripStampLine(text: stamp.text)
          HStack(spacing: 12) { rest(stamp, offersPickUp: offersPickUp) }
        }
      }
    }
  }

  @ViewBuilder
  private func pieces(_ stamp: TripStamp, offersPickUp: Bool) -> some View {
    TripStampLine(text: stamp.text)
    rest(stamp, offersPickUp: offersPickUp)
  }

  @ViewBuilder
  private func rest(_ stamp: TripStamp, offersPickUp: Bool) -> some View {
    if let tail = stamp.tail { Text(tail).lociCoordStyle(10).fixedSize(horizontal: false, vertical: true) }
    if offersPickUp { pickUp(TripProgressCopy.pickUpShort).buttonStyle(.borderless) }
  }

  /// `padding` is what the button's style adds to its height.
  private func pickUp(_ title: String, padding: CGFloat = 0) -> some View {
    Button { live.onPickUp?() } label: {
      Text(title)
        .font(.lociCaption(14).weight(.medium))
        .multilineTextAlignment(.leading)
        .frame(minHeight: LociTheme.minTapTarget - padding)
        .contentShape(.rect)
    }
    .tint(Color.lociPrimary)
    .accessibilityLabel(TripProgressCopy.pickUp)
    .accessibilityIdentifier("trip-pick-up")
  }

  private func earnedLink(_ text: String) -> some View {
    // An empty id is the reader's own achievements, whose title takes no name.
    NavigationLink(value: AppRoute.achievements(userID: "", name: "")) {
      // The list draws the chevron.
      Text(text)
        .font(.lociCaption(14))
        .foregroundStyle(Color.lociMutedInk)
        .multilineTextAlignment(.leading)
        .fixedSize(horizontal: false, vertical: true)
        .frame(minHeight: LociTheme.minTapTarget)
        .contentShape(.rect)
    }
    .buttonStyle(.plain)
  }
}

extension View {
  /// Reads the owner's trip progress while this is on screen, and again after
  /// each tick. It goes on Overview's list, not on the header: the header is
  /// often empty, and a view that draws nothing runs no task.
  func readsTripProgress(_ live: TripOverviewLive?, isOwner: Bool) -> some View {
    modifier(TripProgressReads(live: live, isOwner: isOwner))
  }
}

private struct TripProgressReads: ViewModifier {
  let live: TripOverviewLive?
  let isOwner: Bool

  /// The switch can be answered after the trip is on screen.
  private struct Key: Equatable {
    var mayRead: Bool
    var generation: Int
  }

  func body(content: Content) -> some View {
    let key = live.map { Key(mayRead: isOwner && $0.progressOn(), generation: $0.progress.generation) }
    content.task(id: key) { await live?.progress.load(isOwner: isOwner) }
  }
}
