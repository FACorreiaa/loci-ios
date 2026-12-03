import Foundation
import Testing

@testable import loci

/// A sleep the test releases by hand, so no test waits in real time.
private actor SleepGate {
  private var waiters: [CheckedContinuation<Void, Never>] = []
  private(set) var durations: [Duration] = []

  func wait(_ duration: Duration) async {
    durations.append(duration)
    await withCheckedContinuation { waiters.append($0) }
  }

  var waiting: Int { waiters.count }

  func release(_ index: Int) { waiters[index].resume() }
}

@MainActor
struct ActionToastTests {
  private func center(gate: SleepGate, voiceOver: Bool = false) -> ActionToastCenter {
    ActionToastCenter(
      sleep: { duration in
        await gate.wait(duration)
        try Task.checkCancellation()
      },
      isVoiceOverRunning: { voiceOver },
      announce: { _ in }
    )
  }

  private func waitUntil(_ condition: @MainActor () async -> Bool) async {
    for _ in 0..<1000 {
      if await condition() { return }
      await Task.yield()
    }
  }

  @Test func dismissesAfterDuration() async {
    let gate = SleepGate()
    let center = center(gate: gate)
    center.show("Trip deleted", actionTitle: "Undo")
    #expect(center.current?.message == "Trip deleted")
    await waitUntil { await gate.waiting == 1 }
    await gate.release(0)
    await waitUntil { center.current == nil }
    #expect(center.current == nil)
  }

  @Test func actionRunsOnceAndDismisses() async {
    let gate = SleepGate()
    let center = center(gate: gate)
    var runs = 0
    center.show("Trip deleted", actionTitle: "Undo", action: { runs += 1 })
    await center.performAction()
    await center.performAction()
    #expect(runs == 1)
    #expect(center.current == nil)
  }

  @Test func newToastReplacesOldAndCancelsItsTimer() async {
    let gate = SleepGate()
    let center = center(gate: gate)
    center.show("First")
    await waitUntil { await gate.waiting == 1 }
    center.show("Second")
    await waitUntil { await gate.waiting == 2 }
    #expect(center.current?.message == "Second")
    // The first timer wakes late; it must not dismiss the second toast.
    await gate.release(0)
    for _ in 0..<50 { await Task.yield() }
    #expect(center.current?.message == "Second")
    await gate.release(1)
    await waitUntil { center.current == nil }
    #expect(center.current == nil)
  }

  @Test func dismissClearsCurrent() {
    let center = center(gate: SleepGate())
    center.show("Trip deleted")
    center.dismiss()
    #expect(center.current == nil)
  }

  @Test func voiceOverDoublesDurationAndAnnounces() async {
    let gate = SleepGate()
    var announced: [String] = []
    let center = ActionToastCenter(
      sleep: { await gate.wait($0) },
      isVoiceOverRunning: { true },
      announce: { announced.append($0) }
    )
    center.show("Trip deleted", duration: .seconds(6))
    #expect(center.current?.duration == .seconds(12))
    #expect(announced == ["Trip deleted"])
    await waitUntil { await gate.waiting == 1 }
    #expect(await gate.durations == [.seconds(12)])
  }
}
