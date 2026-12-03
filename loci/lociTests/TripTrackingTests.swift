import Connect
import Foundation
import Testing

@testable import loci

@MainActor struct TripTrackingTests {
  private actor Probes {
    private(set) var count = 0

    func hit() { count += 1 }
  }

  private func store(
    probes: Probes = Probes(),
    signedIn: Bool = true,
    result: @escaping @Sendable () -> TripRPCError?
  ) -> TripTrackingStore {
    TripTrackingStore(
      probe: { () async throws(TripRPCError) in
        await probes.hit()
        if let error = result() { throw error }
      },
      isSignedIn: { signedIn }
    )
  }

  private nonisolated static func error(_ code: Code) -> TripRPCError { TripRPCError(code: code, message: "x") }

  @Test func unimplementedIsOld() async {
    let store = store { Self.error(.unimplemented) }
    await store.refresh()
    #expect(store.support == .old)
  }

  @Test func notFoundIsNew() async {
    for code in [Code.notFound, .invalidArgument, .permissionDenied, .failedPrecondition] {
      let store = store { Self.error(code) }
      await store.refresh()
      #expect(store.support == .new)
    }
  }

  @Test func successIsNew() async {
    let store = store { nil }
    await store.refresh()
    #expect(store.support == .new)
  }

  @Test func networkErrorStaysUnknown() async {
    for code in [Code.unavailable, .deadlineExceeded, .internalError, .unauthenticated, nil] {
      let store = store { TripRPCError(code: code, message: "x") }
      await store.refresh()
      #expect(store.support == .unknown)
    }
  }

  @Test func noteUnimplementedFlipsToOld() async {
    let store = store { nil }
    await store.refresh()
    store.noteUnimplemented()
    #expect(store.support == .old)
  }

  @Test func newIsNotProbedAgain() async {
    let probes = Probes()
    let store = store(probes: probes) { nil }
    await store.refresh()
    await store.refresh()
    #expect(await probes.count == 1)
  }

  @Test func oldIsProbedAgainOnRefresh() async {
    let probes = Probes()
    let store = store(probes: probes) { Self.error(.unimplemented) }
    await store.refresh()
    await store.refresh()
    #expect(await probes.count == 2)
  }

  @Test func signedOutNeverProbes() async {
    let probes = Probes()
    let store = store(probes: probes, signedIn: false) { nil }
    await store.refresh()
    #expect(await probes.count < 1)
    #expect(store.support == .unknown)
  }

  @Test func resetReturnsToUnknown() async {
    let store = store { nil }
    await store.refresh()
    store.reset()
    #expect(store.support == .unknown)
  }
}
