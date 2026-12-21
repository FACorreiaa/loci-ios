import LociConnectProto

/// A trip whose stops were all ticked before the server stamped days has no
/// finish. This asks for each unstamped day once (web: lib/trips/finish-heal.ts).
/// One per trip screen, and only for a trip the server just answered with: a
/// tick written into the copy in hand looks the same and must not be healed.
@MainActor final class FinishHeal {
  typealias CompleteDay =
    @Sendable (_ tripID: String, _ dayID: String, _ stopsDone: Int) async throws(TripRPCError) -> Loci_Gamification_CompleteTripDayResponse

  private let completeDay: CompleteDay
  private var isUsed = false

  init(completeDay: @escaping CompleteDay) {
    self.completeDay = completeDay
  }

  /// Stamps the days of a trip with nothing open and no finish. At most once
  /// for the life of this object, and a failed call ends the run. Answers the
  /// finishing call's points (0 included) when a call finished the trip, else nil.
  func heal(_ trip: Loci_Trip_TripDraft) async -> Int? {
    guard !isUsed else { return nil }
    let days = TripProgress.unstampedDays(trip)
    guard !days.isEmpty else { return nil }
    isUsed = true
    var points: Int?
    for day in days {
      guard let answer = try? await completeDay(trip.id, day.dayID, day.stopsDone) else { break }
      if answer.tripCompleted { points = Int(answer.pointsAwarded) }
    }
    return points
  }
}
