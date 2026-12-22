import LociConnectProto

/// A trip whose stops were all ticked before the server stamped days has no
/// finish. This asks for each unstamped day once (web: lib/trips/finish-heal.ts).
/// One per trip screen, and only for a trip the server just answered with: a
/// tick written into the copy in hand looks the same and must not be healed.
@MainActor final class FinishHeal {
  typealias CompleteDay =
    @Sendable (_ tripID: String, _ dayID: String) async throws(TripRPCError) -> Loci_Gamification_CompleteTripDayResponse

  /// A heal that stamped at least one day.
  struct Healed: Equatable {
    /// What the finishing call paid (0 included). Nil when no call finished the trip.
    var finishPoints: Int?
  }

  private let completeDay: CompleteDay
  private var isUsed = false

  init(completeDay: @escaping CompleteDay) {
    self.completeDay = completeDay
  }

  /// Stamps the days of a trip with nothing open and no finish. At most once
  /// for the life of this object, and a failed call ends the run. Nil when no
  /// day was stamped.
  func heal(_ trip: Loci_Trip_TripDraft) async -> Healed? {
    guard !isUsed else { return nil }
    let days = TripProgress.unstampedDays(trip)
    guard !days.isEmpty else { return nil }
    isUsed = true
    var healed: Healed?
    for dayID in days {
      guard let answer = try? await completeDay(trip.id, dayID) else { break }
      healed = healed ?? Healed()
      if answer.tripCompleted { healed?.finishPoints = Int(answer.pointsAwarded) }
    }
    return healed
  }
}
