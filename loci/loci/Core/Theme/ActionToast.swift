import SwiftUI
import UIKit

/// A short message with an optional action ("Trip deleted" / "Undo").
struct ActionToast: Identifiable, Equatable {
  let id: UUID
  let message: String
  let actionTitle: String?
  let duration: Duration
}

/// Shows one `ActionToast` at a time. A new toast replaces the current one and
/// cancels its timer; the action runs once; VoiceOver doubles the time on screen.
@MainActor @Observable
final class ActionToastCenter {
  static let shared = ActionToastCenter()

  private(set) var current: ActionToast?

  private let sleep: @Sendable (Duration) async throws -> Void
  private let isVoiceOverRunning: () -> Bool
  private let announce: (String) -> Void
  private var pendingAction: (@MainActor () async -> Void)?
  private var timer: Task<Void, Never>?

  init(
    sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
    isVoiceOverRunning: @escaping () -> Bool = { UIAccessibility.isVoiceOverRunning },
    announce: @escaping (String) -> Void = { AccessibilityNotification.Announcement($0).post() }
  ) {
    self.sleep = sleep
    self.isVoiceOverRunning = isVoiceOverRunning
    self.announce = announce
  }

  func show(
    _ message: String,
    actionTitle: String? = nil,
    duration: Duration = .seconds(6),
    action: (@MainActor () async -> Void)? = nil
  ) {
    timer?.cancel()
    let voiceOver = isVoiceOverRunning()
    let toast = ActionToast(
      id: UUID(),
      message: message,
      actionTitle: actionTitle,
      duration: voiceOver ? duration * 2 : duration
    )
    current = toast
    pendingAction = action
    if voiceOver { announce(message) }
    let sleep = sleep
    timer = Task { [weak self] in
      do { try await sleep(toast.duration) } catch { return }
      guard !Task.isCancelled else { return }
      self?.expire(toast.id)
    }
  }

  func dismiss() {
    timer?.cancel()
    timer = nil
    pendingAction = nil
    current = nil
  }

  /// The toast's button: dismisses, then runs the action, once.
  func performAction() async {
    guard let action = pendingAction else { return }
    dismiss()
    await action()
  }

  private func expire(_ id: UUID) {
    guard current?.id == id else { return }
    dismiss()
  }
}

/// The toast over the tabs (`ActionToastCenter`). Reduce Motion fades instead of sliding.
struct ActionToastOverlay: View {
  private let center = ActionToastCenter.shared
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    VStack {
      Spacer()
      if let toast = center.current {
        HStack(spacing: 12) {
          Text(toast.message).font(.lociBody(15)).foregroundStyle(Color.lociInk)
            .frame(maxWidth: .infinity, alignment: .leading)
          if let title = toast.actionTitle {
            Button(title) { Task { await center.performAction() } }
              .font(.lociBody(15).weight(.semibold)).foregroundStyle(Color.lociForest)
          }
        }
        .lociCard()
        .shadow(radius: 6, y: 2)
        .padding(.horizontal, 16)
        // Clear of the tab bar.
        .padding(.bottom, 64)
        .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
        .accessibilityElement(children: .contain)
      }
    }
    .animation(reduceMotion ? nil : .spring(duration: 0.35), value: center.current)
    .allowsHitTesting(center.current != nil)
  }
}

extension View {
  /// For sheets and covers: the tab bar's toast is hidden behind them.
  func actionToastHost() -> some View {
    overlay(alignment: .bottom) { ActionToastOverlay() }
  }
}
