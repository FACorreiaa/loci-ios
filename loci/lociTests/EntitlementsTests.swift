import Foundation
import LociConnectProto
import Testing

@testable import loci

/// Pass 3, Phase 0: the account's plan and limits, read once per sign-in and
/// shown on the You hub. Nothing is gated by it while PlanGating is off.
struct EntitlementsTests {
  private func proto(plan: String, listsUsed: Int32 = 3, listsLimit: Int32 = 5, placesSaved: Int32 = 12, placesLimit: Int32 = 50) -> Loci_Entitlement_V1_Entitlements {
    var e = Loci_Entitlement_V1_Entitlements()
    e.plan = plan
    e.listsUsed = listsUsed
    e.listsLimit = listsLimit
    e.placesSaved = placesSaved
    e.placesLimit = placesLimit
    e.advancedFilters = plan == "pro"
    e.exportFull = plan == "pro"
    return e
  }

  @Test func protoMapsEveryField() {
    let e = Entitlements(proto(plan: "pro", listsUsed: 7, listsLimit: -1, placesSaved: 80, placesLimit: -1))
    #expect(e.plan == "pro")
    #expect(e.listsUsed == 7)
    #expect(e.listsLimit == -1)
    #expect(e.placesSaved == 80)
    #expect(e.placesLimit == -1)
    #expect(e.advancedFilters)
    #expect(e.exportFull)
    #expect(e.isPro)
  }

  @Test func freeDefaultsMatchTheServer() {
    #expect(Entitlements.free.plan == "free")
    #expect(Entitlements.free.listsLimit == 5)
    #expect(Entitlements.free.placesLimit == 50)
    #expect(!Entitlements.free.isPro)
    #expect(!Entitlements.free.advancedFilters)
  }

  @Test func unknownPlanIsFree() {
    #expect(!Entitlements(proto(plan: "")).isPro)
    #expect(!Entitlements(proto(plan: "enterprise")).isPro)
    #expect(Entitlements(proto(plan: "premium_annual")).isPro)
  }

  @Test func remainingIsNilWhenUnlimited() {
    let pro = Entitlements(proto(plan: "pro", listsLimit: -1, placesLimit: -1))
    #expect(pro.listsRemaining == nil)
    #expect(pro.placesRemaining == nil)
    let free = Entitlements(proto(plan: "free", listsUsed: 3, listsLimit: 5, placesSaved: 60, placesLimit: 50))
    #expect(free.listsRemaining == 2)
    #expect(free.placesRemaining == 0, "over the limit never goes negative")
  }

  @Test func chipWording() {
    #expect(Entitlements(proto(plan: "pro", listsLimit: -1, placesLimit: -1)).chipText == "Pro")
    #expect(Entitlements(proto(plan: "free")).chipText == "Free · 3/5 lists · 12/50 places")
    #expect(Entitlements(proto(plan: "free", listsLimit: -1, placesLimit: 50)).chipText == "Free · 12/50 places")
  }

  @MainActor @Test func storeShowsTheCopyFirstThenTheFreshPlanAndKeepsTheCopyOnFailure() async {
    let cache = LocalCache(root: FileManager.default.temporaryDirectory.appending(path: "loci-ent-\(UUID().uuidString)"))
    let fresh = proto(plan: "pro", listsLimit: -1, placesLimit: -1)
    let first = EntitlementsStore(cache: cache, fetch: { fresh })
    #expect(first.current == .free)
    await first.refresh(userID: "u-1")
    #expect(first.current.isPro)
    #expect(first.current.plan == "pro")

    let offline = EntitlementsStore(cache: cache, fetch: { throw APIError.network("down") })
    await offline.refresh(userID: "u-1")
    #expect(offline.current.isPro, "the last known plan stays while the fetch fails")

    let other = EntitlementsStore(cache: cache, fetch: { throw APIError.network("down") })
    await other.refresh(userID: "u-2")
    #expect(other.current == .free, "another account has no copy")

    offline.reset()
    #expect(offline.current == .free)
  }

  @MainActor @Test func storeWithoutAUserStaysFree() async {
    let cache = LocalCache(root: FileManager.default.temporaryDirectory.appending(path: "loci-ent-\(UUID().uuidString)"))
    let store = EntitlementsStore(cache: cache, fetch: { Issue.record("no fetch without a user"); return Loci_Entitlement_V1_Entitlements() })
    await store.refresh(userID: nil)
    #expect(store.current == .free)
  }

  @Test func protoMapsFixMyDay() {
    var p = proto(plan: "free")
    p.fixMyDay = true
    #expect(Entitlements(p).fixMyDay)
    #expect(!Entitlements.free.fixMyDay)
  }

  /// Answers in order (the last repeats), counting every call.
  private actor Script {
    private var answers: [Result<Bool, APIError>]
    private let tripProgress: Bool
    private(set) var calls = 0

    init(_ answers: [Result<Bool, APIError>], tripProgress: Bool = false) {
      self.answers = answers
      self.tripProgress = tripProgress
    }

    func next() throws -> Loci_Entitlement_V1_Entitlements {
      calls += 1
      let answer = answers.count > 1 ? answers.removeFirst() : answers[0]
      var e = Loci_Entitlement_V1_Entitlements()
      e.plan = "free"
      e.fixMyDay = try answer.get()
      e.tripProgress = tripProgress
      return e
    }
  }

  private final class Clock {
    var now = Date(timeIntervalSince1970: 1_000_000)
  }

  private func tempCache() -> LocalCache {
    LocalCache(root: FileManager.default.temporaryDirectory.appending(path: "loci-ent-\(UUID().uuidString)"))
  }

  @MainActor @Test func unimplementedHoldsTheSwitchOffUntilAFreshRefresh() async {
    let script = Script([.success(true), .failure(.network("down")), .success(true)])
    let store = EntitlementsStore(cache: tempCache(), fetch: { try await script.next() })
    await store.refresh(userID: "u-1")
    #expect(store.fixMyDay)
    store.noteFixMyDayUnavailable()
    #expect(!store.fixMyDay)
    await store.refresh(userID: "u-1")
    #expect(!store.fixMyDay, "a cached or stale copy does not lift the hold")
    await store.refresh(userID: "u-1")
    #expect(store.fixMyDay, "a fresh answer does")
  }

  @MainActor @Test func anAccountSwitchClearsTheHold() async {
    let script = Script([.success(true)])
    let store = EntitlementsStore(cache: tempCache(), fetch: { try await script.next() })
    await store.refresh(userID: "u-a")
    store.noteFixMyDayUnavailable()
    #expect(!store.fixMyDay)
    await store.refresh(userID: "u-b")
    #expect(store.fixMyDay, "B's real answer applies, A's hold does not carry over")
  }

  @MainActor @Test func anAccountSwitchClearsTheHoldEvenWhenTheFetchFails() async {
    let script = Script([.success(true), .failure(.network("down"))])
    let store = EntitlementsStore(cache: tempCache(), fetch: { try await script.next() })
    await store.refresh(userID: "u-a")
    store.noteFixMyDayUnavailable()
    await store.refresh(userID: "u-b")
    #expect(!store.fixMyDay, "no answer for B at all: free, not a leftover hold")
    #expect(store.current == .free)
  }

  @MainActor @Test func refreshIfStaleRunsAtMostOncePerFiveMinutes() async {
    let script = Script([.success(true)])
    let clock = Clock()
    let store = EntitlementsStore(cache: tempCache(), fetch: { try await script.next() }, now: { clock.now })
    let t0 = clock.now
    await store.refreshIfStale(userID: "u-1")
    clock.now = t0.addingTimeInterval(299)
    await store.refreshIfStale(userID: "u-1")
    #expect(await script.calls == 1)
    clock.now = t0.addingTimeInterval(301)
    await store.refreshIfStale(userID: "u-1")
    #expect(await script.calls == 2)
  }

  /// Final review 11: the trip screen waits for the switch only until the first answer, cached or fresh.
  @MainActor @Test func theStoreSaysWhenThePlanIsKnown() async {
    let cache = tempCache()
    let fresh = EntitlementsStore(cache: cache, fetch: { try await Script([.success(true)]).next() })
    #expect(!fresh.hasAnswer)
    await fresh.refresh(userID: "u-1")
    #expect(fresh.hasAnswer)
    let offline = EntitlementsStore(cache: cache, fetch: { throw APIError.network("down") })
    await offline.refresh(userID: "u-1")
    #expect(offline.hasAnswer, "the phone's copy is an answer")
    await offline.refresh(userID: "u-2")
    #expect(!offline.hasAnswer, "another account with no copy has none")
    fresh.reset()
    #expect(!fresh.hasAnswer)
  }

  @MainActor @Test func resetClearsTheHoldAndTheThrottle() async {
    let script = Script([.success(true)])
    let store = EntitlementsStore(cache: tempCache(), fetch: { try await script.next() }, now: { Date(timeIntervalSince1970: 1_000_000) })
    await store.refreshIfStale(userID: "u-1")
    store.noteFixMyDayUnavailable()
    store.reset()
    await store.refreshIfStale(userID: "u-2")
    #expect(await script.calls == 2)
    #expect(store.fixMyDay)
  }

  @Test func protoMapsTripProgress() {
    var p = proto(plan: "free")
    p.tripProgress = true
    #expect(Entitlements(p).tripProgress)
    #expect(!Entitlements.free.tripProgress)
  }

  @MainActor @Test func eachSwitchHasItsOwnHold() async {
    let script = Script([.success(true)], tripProgress: true)
    let store = EntitlementsStore(cache: tempCache(), fetch: { try await script.next() })
    await store.refresh(userID: "u-1")
    store.noteTripProgressUnavailable()
    #expect(!store.tripProgress)
    #expect(store.fixMyDay, "a trip-progress refusal leaves Fix my day on")
    store.noteFixMyDayUnavailable()
    await store.refresh(userID: "u-1")
    #expect(store.tripProgress && store.fixMyDay, "a fresh answer lifts both")
  }

  @MainActor @Test func resetAndAnAccountSwitchClearTheProgressHold() async {
    let script = Script([.success(true)], tripProgress: true)
    let store = EntitlementsStore(cache: tempCache(), fetch: { try await script.next() })
    await store.refresh(userID: "u-1")
    store.noteTripProgressUnavailable()
    await store.refresh(userID: "u-2")
    #expect(store.tripProgress)
    store.noteTripProgressUnavailable()
    store.reset()
    #expect(!store.tripProgress, "free, no user")
    await store.refresh(userID: "u-2")
    #expect(store.tripProgress)
  }
}
