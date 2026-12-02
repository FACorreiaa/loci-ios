import Connect
import Foundation
import LociConnectProto
import SwiftProtobuf
import Testing

@testable import loci

@MainActor struct TripsListStoreTests {
  /// Records calls and serves lists, like the closure fakes in TripBackedDaysTests.
  private actor Server {
    var calls: [String] = []
    var lists: [Loci_Trip_TripListFilter: [Loci_Trip_TripDraft]] = [:]
    var renameError: TripRPCError?
    var version: Int64 = 7
    var restoreError: TripRPCError?
    var blocked: Set<Loci_Trip_TripListFilter> = []

    func record(_ call: String) { calls.append(call) }
    func set(_ filter: Loci_Trip_TripListFilter, _ trips: [Loci_Trip_TripDraft]) { lists[filter] = trips }
    func list(_ filter: Loci_Trip_TripListFilter) -> [Loci_Trip_TripDraft] { lists[filter] ?? [] }
    func block(_ filter: Loci_Trip_TripListFilter) { blocked.insert(filter) }
    func unblock(_ filter: Loci_Trip_TripListFilter) { blocked.remove(filter) }
    func isBlocked(_ filter: Loci_Trip_TripListFilter) -> Bool { blocked.contains(filter) }

    var probe: (@Sendable @MainActor () -> Int)?
    var countsAtAllList: [Int] = []

    func setProbe(_ probe: @escaping @Sendable @MainActor () -> Int) { self.probe = probe }
    func recordAllList() async { if let probe { countsAtAllList.append(await probe()) } }

    func failRestore(_ error: TripRPCError) { restoreError = error }
    func failRename(_ error: TripRPCError) { renameError = error }
  }

  private nonisolated static func trip(_ id: String, owner: Bool = true, kept: Bool = true) -> Loci_Trip_TripDraft {
    var trip = Loci_Trip_TripDraft()
    trip.id = id
    trip.title = "Trip \(id)"
    trip.version = 7
    if !owner { trip.owner.displayName = "Ana" }
    if kept { trip.savedAt.seconds = 1 }
    return trip
  }

  private func client(_ server: Server) -> TripTrackingClient {
    TripTrackingClient(
      list: { filter, include throws(TripRPCError) in
        await server.record("list \(filter) \(include)")
        if filter == .unspecified { await server.recordAllList() }
        while await server.isBlocked(filter) { try? await Task.sleep(for: .milliseconds(5)) }
        return await server.list(filter)
      },
      get: { id throws(TripRPCError) in
        await server.record("get \(id)")
        return Self.trip(id)
      },
      setKept: { id, kept throws(TripRPCError) in
        await server.record("setKept \(id) \(kept)")
        return Self.trip(id, kept: kept)
      },
      rename: { id, title, version throws(TripRPCError) in
        await server.record("rename \(id) \(title) \(version)")
        if let error = await server.renameError { throw error }
        return Self.trip(id)
      },
      delete: { id throws(TripRPCError) in await server.record("delete \(id)") },
      restoreDeleted: { id throws(TripRPCError) in
        await server.record("restore \(id)")
        if let error = await server.restoreError { throw error }
        return Self.trip(id)
      },
      addDay: { _, _, _ throws(TripRPCError) in throw TripRPCError(code: nil, message: "unused") },
      removeDay: { _, _, _ throws(TripRPCError) in throw TripRPCError(code: nil, message: "unused") },
      setStopNote: { _, _, _, _ throws(TripRPCError) in throw TripRPCError(code: nil, message: "unused") },
      versions: { _ throws(TripRPCError) in [] },
      restoreVersion: { _, _, _ throws(TripRPCError) in throw TripRPCError(code: nil, message: "unused") },
      copy: { id throws(TripRPCError) in
        await server.record("copy \(id)")
        return Self.trip("copy-of-\(id)")
      }
    )
  }

  private struct Rig {
    let store: TripsListStore
    let server: Server
    let cache: LocalCache
    let toasts: ActionToastCenter
    let changes: TripListChanges
  }

  private func rig(support: TripTrackingSupport = .new) async -> Rig {
    let cache = LocalCache(root: FileManager.default.temporaryDirectory.appending(path: "loci-cache-\(UUID().uuidString)"))
    let server = Server()
    let tracking = TripTrackingStore(
      probe: { () async throws(TripRPCError) in
        if support == .old { throw TripRPCError(code: .unimplemented, message: "x") }
      },
      isSignedIn: { support != .unknown }
    )
    await tracking.refresh()
    let toasts = ActionToastCenter(sleep: { _ in try await Task.sleep(for: .seconds(3600)) }, isVoiceOverRunning: { false }, announce: { _ in })
    let changes = TripListChanges()
    let store = TripsListStore(client: client(server), tracking: tracking, toasts: toasts, cache: cache, changes: changes)
    return Rig(store: store, server: server, cache: cache, toasts: toasts, changes: changes)
  }

  @Test func oldServerLoadsAllAndHidesChips() async {
    let rig = await rig(support: .old)
    await rig.server.set(.unspecified, [Self.trip("a")])
    await rig.store.load()
    #expect(!rig.store.showsChips)
    #expect(rig.store.trips.map(\.id) == ["a"])
    #expect(await rig.server.calls == ["list unspecified true"])
    #expect(!rig.store.canAct(on: Self.trip("a")))
  }

  @Test func keptFilterRequestsKept() async {
    let rig = await rig()
    await rig.server.set(.kept, [Self.trip("k")])
    await rig.store.load()
    #expect(rig.store.showsChips)
    #expect(rig.store.trips.map(\.id) == ["k"])
    #expect(await rig.server.calls.first == "list kept true")
    rig.store.filter = .drafts
    await rig.store.load()
    #expect(await rig.server.calls.contains("list drafts true"))
    #expect(await rig.cache.get(Loci_Trip_ListTripsResponse.self, kind: .trips, id: "drafts") != nil)
  }

  @Test func deleteRemovesRowEvictsCacheAndUndoRestores() async throws {
    let rig = await rig()
    await rig.server.set(.kept, [Self.trip("a"), Self.trip("b")])
    await rig.server.set(.unspecified, [Self.trip("a"), Self.trip("b")])
    await rig.store.load()
    let doomed = try #require(rig.store.trips.first)
    await rig.store.delete(doomed)
    #expect(rig.store.trips.map(\.id) == ["b"])
    #expect(rig.store.allTrips.map(\.id) == ["b"])
    #expect(await rig.cache.get(Loci_Trip_ListTripsResponse.self, kind: .trips, id: "kept")?.value.trips.map(\.id) == ["b"])
    #expect(await rig.cache.get(Loci_Trip_ListTripsResponse.self, kind: .trips, id: "all")?.value.trips.map(\.id) == ["b"])
    #expect(rig.toasts.current?.message == "Trip deleted")
    #expect(rig.toasts.current?.actionTitle == "Undo")

    await rig.server.set(.kept, [Self.trip("a"), Self.trip("b")])
    await rig.toasts.performAction()
    #expect(await rig.server.calls.contains("restore a"))
    #expect(rig.store.trips.map(\.id) == ["a", "b"])
  }

  @Test func everyMembershipMutationBumpsTheTripsChangedSignal() async {
    let rig = await rig()
    let trip = Self.trip("a")
    await rig.store.delete(trip)
    #expect(rig.changes.count == 1)
    await rig.toasts.performAction()
    #expect(rig.changes.count >= 2)
    let before = rig.changes.count
    await rig.store.setKept(trip, true)
    await rig.store.duplicate(trip)
    await rig.store.rename(trip, to: "x")
    #expect(rig.changes.count >= before + 3)
  }

  @Test func undoStillRestoresAfterTheEditorIsDismissed() async {
    let rig = await rig()
    var store: TripsListStore? = rig.store
    // Delete on a store no view holds, as the editor does before it pops.
    await store?.delete(Self.trip("gone"))
    store = nil
    #expect(rig.toasts.current?.message == "Trip deleted")
    await rig.toasts.performAction()
    #expect(await rig.server.calls.contains("restore gone"))
    #expect(rig.toasts.current == nil)
  }

  @Test func memberTripHasNoActions() async {
    let rig = await rig()
    let member = Self.trip("m", owner: false)
    #expect(!rig.store.canAct(on: member))
    await rig.store.rename(member, to: "x")
    await rig.store.delete(member)
    await rig.store.duplicate(member)
    await rig.store.setKept(member, false)
    await rig.store.restore(member)
    #expect(await rig.server.calls.isEmpty)
    #expect(rig.toasts.current == nil)
    #expect(rig.store.canAct(on: Self.trip("own")))
  }

  @Test func renameFetchesTheTripFirstAndUsesItsVersion() async {
    let rig = await rig()
    await rig.store.rename(Self.trip("a"), to: "Lisbon")
    let calls = await rig.server.calls
    #expect(calls.prefix(2) == ["get a", "rename a Lisbon 7"])
  }

  @Test func renameConflictReloadsAndSetsNotice() async {
    let rig = await rig()
    await rig.server.failRename(TripRPCError(code: .failedPrecondition, message: "stale"))
    await rig.server.set(.kept, [Self.trip("a")])
    await rig.store.rename(Self.trip("a"), to: "Lisbon")
    #expect(rig.store.notice == "This trip changed. Try again.")
    #expect(await rig.server.calls.contains("list kept true"))
    #expect(rig.store.trips.map(\.id) == ["a"])
    #expect(rig.store.error == nil)
  }

  @Test func loadAlsoRefreshesAll() async {
    let rig = await rig()
    await rig.server.set(.kept, [Self.trip("k")])
    await rig.server.set(.unspecified, [Self.trip("k"), Self.trip("d", kept: false)])
    await rig.store.load()
    #expect(await rig.server.calls == ["list kept true", "list unspecified true"])
    #expect(rig.store.allTrips.map(\.id) == ["k", "d"])
    #expect(await rig.cache.get(Loci_Trip_ListTripsResponse.self, kind: .trips, id: "all")?.value.trips.map(\.id) == ["k", "d"])
    #expect(await rig.cache.get(Loci_Trip_ListTripsResponse.self, kind: .trips, id: "kept")?.value.trips.map(\.id) == ["k"])
  }

  @Test func setKeptReloadsTheCurrentChipAndAll() async {
    let rig = await rig()
    await rig.store.setKept(Self.trip("a"), false)
    #expect(await rig.server.calls == ["setKept a false", "list kept true", "list unspecified true"])
  }

  @Test func setKeptBumpsOnlyAfterAllIsRefreshed() async {
    let rig = await rig()
    let changes = rig.changes
    await rig.server.setProbe { changes.count }
    await rig.server.set(.unspecified, [Self.trip("a", kept: false)])
    await rig.store.setKept(Self.trip("a"), false)
    // "all" was fetched before the signal, so Home's re-read sees the un-keep.
    #expect(await rig.server.countsAtAllList == [0])
    #expect(rig.changes.count == 1)
    let cached = await rig.cache.get(Loci_Trip_ListTripsResponse.self, kind: .trips, id: "all")?.value.trips
    #expect(cached?.map(\.hasSavedAt) == [false])
  }

  @Test func duplicateFailureReloadsWithoutRetrying() async {
    let rig = await rig()
    await rig.store.duplicate(Self.trip("a"))
    let calls = await rig.server.calls
    #expect(calls.filter { $0 == "copy a" }.count == 1)
    #expect(calls.contains("list kept true"))
  }

  @Test func renameTitleIsTrimmedAndBounded() {
    #expect(RenameTripSheet.isValid("  Lisbon "))
    #expect(!RenameTripSheet.isValid("   "))
    #expect(RenameTripSheet.isValid(String(repeating: "a", count: 120)))
    #expect(!RenameTripSheet.isValid(String(repeating: "a", count: 121)))
    #expect(RenameTripSheet.trimmed("  Lisbon ") == "Lisbon")
  }

  private func waitForCall(_ call: String, on server: Server) async {
    while !(await server.calls.contains(call)) { try? await Task.sleep(for: .milliseconds(5)) }
  }

  @Test func switchingChipsMidLoadKeepsTheNewChipsRows() async {
    let rig = await rig()
    await rig.server.set(.kept, [Self.trip("k")])
    await rig.server.set(.drafts, [Self.trip("d", kept: false)])
    await rig.server.block(.kept)
    let first = Task { await rig.store.load() }
    await waitForCall("list kept true", on: rig.server)
    first.cancel()
    rig.store.filter = .drafts
    await rig.store.load()
    await rig.server.unblock(.kept)
    await first.value
    #expect(rig.store.trips.map(\.id) == ["d"])
    #expect(rig.store.error == nil)
  }

  @Test func uncachedChipSwitchShowsNoRowsFromThePreviousChip() async {
    let rig = await rig()
    await rig.server.set(.kept, [Self.trip("k")])
    await rig.store.load()
    #expect(rig.store.trips.map(\.id) == ["k"])
    await rig.server.block(.deleted)
    rig.store.filter = .deleted
    let switched = Task { await rig.store.load() }
    await waitForCall("list deleted false", on: rig.server)
    #expect(rig.store.trips.isEmpty)
    await rig.server.unblock(.deleted)
    await switched.value
  }

  @Test func undoFailureShowsAToast() async {
    let rig = await rig()
    await rig.store.delete(Self.trip("a"))
    await rig.server.failRestore(TripRPCError(code: .unavailable, message: "offline"))
    await rig.toasts.performAction()
    #expect(rig.toasts.current?.message == "Could not restore the trip")
  }
}
