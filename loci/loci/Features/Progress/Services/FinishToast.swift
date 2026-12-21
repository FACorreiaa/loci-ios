import Foundation
import LociConnectProto

/// A tick the server answered for, with what the chip needs to name it: the day the
/// tick was on (its own, not the one on screen) and the trip's title.
nonisolated struct TickAnswer: Equatable, Sendable {
  var mark: StopMark
  var response: Loci_Gamification_MarkStopResponse
  /// The tick's day in the trip; nil when the trip no longer has it.
  var dayNumber: Int?
  var tripTitle: String
}

/// The chip a tick raises. A finished day or trip is said behind the trip
/// progress switch; with it off, a tick that paid shows "+8 · Stop done", as it
/// always has.
nonisolated enum FinishToast {
  struct Chip: Equatable, Sendable {
    var label: String
    var points: Int

    /// A finished day or trip, which a later chip in the same burst must not cover.
    var isFinish: Bool { label != TripProgressCopy.stopDone }
  }

  /// First match wins. One answer that both finishes the trip and makes every
  /// stop done says only "Every stop · {trip}", with no points.
  static func chip(
    dayFinished: Bool,
    tripFinished: Bool,
    everyStop: Bool,
    points: Int,
    dayNumber: Int?,
    tripTitle: String,
    progressOn: Bool
  ) -> Chip? {
    guard progressOn else { return points > 0 ? Chip(label: TripProgressCopy.stopDone, points: points) : nil }
    if everyStop, !tripTitle.isEmpty { return Chip(label: TripProgressCopy.everyStop(tripTitle), points: 0) }
    if tripFinished { return Chip(label: TripProgressCopy.tripFinished, points: points) }
    if dayFinished, let dayNumber { return Chip(label: TripProgressCopy.dayFinished(dayNumber), points: points) }
    return points > 0 ? Chip(label: TripProgressCopy.stopDone, points: points) : nil
  }
}

/// Shows what a tick or a finish raised, the way the rest of the app shows
/// points: a chip that pays goes through `show`, one that pays nothing through `say`.
enum TickCelebration {
  /// One answered tick: its chip, then any badge.
  static func show(_ answer: TickAnswer, progressOn: Bool, feedback: PointsFeedback = .shared) {
    let response = answer.response
    let chip = FinishToast.chip(
      dayFinished: response.dayFinished,
      tripFinished: response.tripFinished,
      everyStop: response.everyStop,
      points: Int(response.pointsAwarded),
      dayNumber: answer.dayNumber,
      tripTitle: answer.tripTitle,
      progressOn: progressOn
    )
    if let chip { present(chip, on: feedback) }
    feedback.unlocked(response.unlocked)
  }

  /// The trip's half of a finish that came from no tick (the heal, "Mark them
  /// seen"), for callers that hold the switch on: "Every stop · {trip}" or
  /// "Trip finished", and nothing when neither happened.
  static func finish(tripFinished: Bool, everyStop: Bool, points: Int, tripTitle: String, feedback: PointsFeedback = .shared) {
    guard tripFinished || everyStop else { return }
    // Points only with a finished trip, so a nameless "every stop" never reads as "Stop done".
    let chip = FinishToast.chip(
      dayFinished: false,
      tripFinished: tripFinished,
      everyStop: everyStop,
      points: tripFinished ? points : 0,
      dayNumber: nil,
      tripTitle: tripTitle,
      progressOn: true
    )
    if let chip { present(chip, on: feedback) }
  }

  private static func present(_ chip: FinishToast.Chip, on feedback: PointsFeedback) {
    if chip.points > 0 {
      feedback.show(points: chip.points, label: chip.label, holds: chip.isFinish)
    } else {
      feedback.say(chip.label)
    }
  }
}
