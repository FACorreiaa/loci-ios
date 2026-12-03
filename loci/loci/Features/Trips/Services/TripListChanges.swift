import Observation

/// Bumped by every trip mutation that changes what the lists show: delete,
/// Undo, restore, keep, duplicate, rename and a history restore. The mutation
/// writes "all" first, then bumps. It is the only thing that reloads a screen:
/// My trips and Saved reload their lists, Home re-reads "all".
@MainActor @Observable final class TripListChanges {
  static let shared = TripListChanges()

  private(set) var count = 0

  func bump() { count += 1 }
}
