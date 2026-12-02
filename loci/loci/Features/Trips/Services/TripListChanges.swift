import Observation

/// Bumped by every trip mutation that changes what the lists show: delete,
/// Undo, restore, keep, duplicate, rename and a history restore. My trips and
/// Saved reload when it changes, which also refreshes the "all" list.
@MainActor @Observable final class TripListChanges {
  static let shared = TripListChanges()

  private(set) var count = 0

  func bump() { count += 1 }
}
