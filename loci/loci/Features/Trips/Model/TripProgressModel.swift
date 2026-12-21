import Foundation
import LociConnectProto
import Observation
import SwiftProtobuf

/// What the server knows of an owner's trip beyond the trip itself: the stops
/// whose place they had already been to, and what the trip earned them.
@MainActor @Observable final class TripProgressModel {
  enum Marked: Equatable {
    case marked(Loci_Gamification_MarkSeenStopsResponse)
    /// The server took the call and marked nothing.
    case none  // swiftlint:disable:this discouraged_none_name
    case failed
    case off
  }

  /// Stop id to when it was seen; a nil date when the server gave none.
  private(set) var seenBefore: [String: Date?] = [:]
  private(set) var earned: [Loci_Achievement_AchievementSummary] = []
  private(set) var isMarking = false
  /// Moved on by `invalidate()`: each generation is asked for once, and
  /// Overview asks again when it moves.
  private(set) var generation = 0

  @ObservationIgnored private let tripID: String
  @ObservationIgnored private let client: TripProgressClient
  @ObservationIgnored private let switchOn: @MainActor () -> Bool
  @ObservationIgnored private let noteOff: @MainActor () -> Void
  @ObservationIgnored private var asked: Int?
  /// The generation shown, so a late answer never covers a newer one.
  @ObservationIgnored private var shown = 0

  init(
    tripID: String,
    client: TripProgressClient = .live,
    switchOn: @escaping @MainActor () -> Bool,
    noteOff: @escaping @MainActor () -> Void = { EntitlementsStore.shared.noteTripProgressUnavailable() }
  ) {
    self.tripID = tripID
    self.client = client
    self.switchOn = switchOn
    self.noteOff = noteOff
  }

  /// Asks once, and again only after `invalidate()` or a failure.
  func load(isOwner: Bool) async {
    guard isOwner, switchOn(), asked != generation else { return }
    let mine = generation
    asked = mine
    do {
      let answer = try await client.get(tripID)
      guard mine >= shown else { return }
      shown = mine
      seenBefore = Dictionary(
        answer.seenBefore.map { ($0.stopID, $0.hasVisitedAt ? $0.visitedAt.date : nil) }
      ) { first, _ in first }
      earned = answer.earned
    } catch {
      if error.isUnimplemented {
        noteOff()
        seenBefore = [:]
        earned = []
      } else if asked == mine {
        asked = nil
      }
    }
  }

  /// Something changed what the server would answer: the next `load` asks again.
  func invalidate() {
    generation += 1
  }

  func markSeen(_ stopIDs: [String]) async -> Marked {
    guard switchOn() else { return .off }
    let answer: Loci_Gamification_MarkSeenStopsResponse
    isMarking = true
    do {
      answer = try await client.markSeen(tripID, stopIDs)
      isMarking = false
    } catch {
      isMarking = false
      guard error.isUnimplemented else { return .failed }
      noteOff()
      return .off
    }
    invalidate()
    await load(isOwner: true)
    return answer.markedStopIds.isEmpty ? .none : .marked(answer)
  }
}
