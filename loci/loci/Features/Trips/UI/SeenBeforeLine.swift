import LociConnectProto
import SwiftUI

/// Which of the trip's stops "Mark them seen" is about.
nonisolated enum SeenBefore {
  /// The stops the server matched that are still open or skipped as shown, in trip order.
  static func stopIDs(
    trip: Loci_Trip_TripDraft, seen: [String: Date?], statusOf: (String) -> LiveStopStatus?
  ) -> [String] {
    trip.days.flatMap(\.stops)
      .filter { seen[$0.id] != nil && (statusOf($0.id) ?? LiveStopStatus($0.status)) != .done }
      .map(\.id)
  }

  /// The stop is as "Mark them seen" left it: done, and not by a tick. Undo
  /// leaves one the traveller has skipped or walked since.
  static func isAsMarked(
    _ stopID: String, trip: Loci_Trip_TripDraft, statusOf: (String) -> LiveStopStatus?
  ) -> Bool {
    guard let stop = trip.days.lazy.flatMap(\.stops).first(where: { $0.id == stopID }) else { return false }
    return stop.fromHistory && (statusOf(stopID) ?? LiveStopStatus(stop.status)) == .done
  }
}

/// Above day 1: how many of the trip's places the owner had already seen, and
/// the one tap that marks them. A section of its own, and none with nothing to mark.
struct SeenBeforeLine: View {
  let live: TripOverviewLive
  let isOwner: Bool
  /// The server has confirmed the trip on screen.
  let isOnline: Bool

  @State private var error: String?
  /// The stops waiting on a yes, because marking them finishes the trip.
  @State private var asking: [String]?

  private var stopIDs: [String] {
    guard isOwner, live.progressOn() else { return [] }
    return SeenBefore.stopIDs(trip: live.trip(), seen: live.progress.seenBefore, statusOf: live.status)
  }

  var body: some View {
    let ids = stopIDs
    if !ids.isEmpty {
      Section {
        VStack(alignment: .leading, spacing: 4) {
          Text(TripProgressCopy.alreadySeen(ids.count))
            .font(.lociCaption(14))
            .foregroundStyle(Color.lociInk)
            .fixedSize(horizontal: false, vertical: true)
          button(ids)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("seen-before")
        .errorAlert($error)
      }
    }
  }

  private func button(_ ids: [String]) -> some View {
    Button {
      if TripProgress.isFinished(live.trip(), byMarking: ids, statusOf: live.status) {
        asking = ids
      } else {
        mark(ids)
      }
    } label: {
      Text(TripProgressCopy.markSeenButton(ids.count))
        .font(.lociCaption(14).weight(.medium))
        .multilineTextAlignment(.leading)
        // The bordered style adds 14 to the height.
        .frame(minHeight: LociTheme.minTapTarget - 14)
    }
    // Only the button takes the tap, not the row around it.
    .buttonStyle(.bordered)
    .tint(Color.lociPrimary)
    .disabled(live.progress.isMarking || !isOnline)
    .accessibilityLabel(TripProgressCopy.markSeenSpoken(ids.count))
    .confirmationDialog(
      TripProgressCopy.finishAsk,
      isPresented: Binding(get: { asking != nil }, set: { if !$0 { asking = nil } }),
      titleVisibility: .visible,
      presenting: asking
    ) { asked in
      Button(TripProgressCopy.markAndFinish) { mark(asked) }
      Button("Cancel", role: .cancel) {}
    } message: { _ in
      Text(TripProgressCopy.finishAskDetail)
    }
  }

  private func mark(_ ids: [String]) {
    Task { error = await Self.mark(ids, live: live, toasts: .shared) }
  }

  /// Marks the stops and says what came of it. The error to show, or nil.
  /// Holds nothing of the view: the toast's Undo may run after it is gone.
  static func mark(
    _ ids: [String], live: TripOverviewLive, toasts: ActionToastCenter, feedback: PointsFeedback = .shared
  ) async -> String? {
    switch await live.progress.markSeen(ids) {
    case .marked(let response):
      let marked = response.markedStopIds
      // Noted first, so the rows and Undo hold even when the read fails. The read
      // goes through the store, so a running walk is never handed an older trip.
      live.noteSeen(marked)
      await live.reload()
      toasts.show(TripProgressCopy.markedSeen(marked.count), actionTitle: TripProgressCopy.undo) {
        for id in marked where SeenBefore.isAsMarked(id, trip: live.trip(), statusOf: live.status) {
          await live.markAnywhere(id, .open)
        }
      }
      TickCelebration.finish(
        tripFinished: response.tripFinished,
        everyStop: response.everyStop,
        points: 0,
        tripTitle: live.trip().title,
        feedback: feedback
      )
      feedback.unlocked(response.unlocked)
      return nil
    case .failed:
      return TripProgressCopy.markSeenFailed
    case .none:
      // The server has these stops otherwise than the phone showed them.
      await live.reload()
      return nil
    case .off:
      return nil
    }
  }
}
