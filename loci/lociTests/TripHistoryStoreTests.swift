import Connect
import Foundation
import LociConnectProto
import SwiftProtobuf
import Testing

@testable import loci

@MainActor struct TripHistoryStoreTests {
  private actor Server {
    var calls: [String] = []
    var rows: [Loci_Trip_TripVersion] = []
    var restoreError: TripRPCError?
    var versionsError: TripRPCError?

    func record(_ call: String) { calls.append(call) }
    func set(rows: [Loci_Trip_TripVersion]) { self.rows = rows }
    func failRestore(_ error: TripRPCError?) { restoreError = error }
    func failVersions(_ error: TripRPCError?) { versionsError = error }
  }

  private nonisolated static func row(_ version: Int64, summary: String = "", source: String = "editor") -> Loci_Trip_TripVersion {
    var row = Loci_Trip_TripVersion()
    row.version = version
    row.summary = summary
    row.source = source
    row.createdAt.seconds = 1_700_000_000 + version
    return row
  }

  private func client(_ server: Server) -> TripTrackingClient {
    let unused = TripRPCError(code: nil, message: "unused")
    return TripTrackingClient(
      list: { _, _ throws(TripRPCError) in throw unused },
      get: { _ throws(TripRPCError) in throw unused },
      setKept: { _, _ throws(TripRPCError) in throw unused },
      rename: { _, _, _ throws(TripRPCError) in throw unused },
      delete: { _ throws(TripRPCError) in throw unused },
      restoreDeleted: { _ throws(TripRPCError) in throw unused },
      addDay: { _, _, _ throws(TripRPCError) in throw unused },
      removeDay: { _, _, _ throws(TripRPCError) in throw unused },
      setStopNote: { _, _, _, _ throws(TripRPCError) in throw unused },
      versions: { id throws(TripRPCError) in
        await server.record("versions \(id)")
        if let error = await server.versionsError { throw error }
        return await server.rows
      },
      restoreVersion: { id, version, base throws(TripRPCError) in
        await server.record("restore \(id) \(version) \(base)")
        if let error = await server.restoreError { throw error }
        var trip = Loci_Trip_TripDraft()
        trip.id = id
        trip.version = base + 1
        return trip
      },
      copy: { _ throws(TripRPCError) in throw unused }
    )
  }

  @Test func sourceLabelsMapKnownValuesAndDefault() {
    #expect(TripHistoryStore.sourceLabel("editor") == "Edited")
    #expect(TripHistoryStore.sourceLabel("note") == "Note")
    #expect(TripHistoryStore.sourceLabel("rename") == "Renamed")
    #expect(TripHistoryStore.sourceLabel("restore") == "Restored")
    #expect(TripHistoryStore.sourceLabel("chat") == "Lugarly")
    #expect(TripHistoryStore.sourceLabel("save") == "Saved")
    #expect(TripHistoryStore.sourceLabel("") == "Saved")
  }

  @Test func emptySummaryShowsVersionN() {
    #expect(TripHistoryStore.title(Self.row(4)) == "Version 4")
    #expect(TripHistoryStore.title(Self.row(4, summary: "  ")) == "Version 4")
    #expect(TripHistoryStore.title(Self.row(4, summary: "Added Sintra")) == "Added Sintra")
  }

  @Test func currentVersionHasNoRestore() async {
    let server = Server()
    await server.set(rows: [Self.row(3), Self.row(2)])
    let store = TripHistoryStore(tripID: "t", client: client(server))
    await store.load()
    #expect(store.rows.map(\.version) == [3, 2])
    #expect(!store.canRestore(Self.row(3), currentVersion: 3))
    #expect(store.canRestore(Self.row(2), currentVersion: 3))
  }

  @Test func restoreReturnsTheNewTrip() async {
    let server = Server()
    let store = TripHistoryStore(tripID: "t", client: client(server))
    let trip = await store.restore(version: 2, baseVersion: 5)
    #expect(trip?.id == "t")
    #expect(trip?.version == 6)
    #expect(await server.calls == ["restore t 2 5"])
    #expect(store.notice == nil)
    #expect(store.error == nil)
  }

  @Test func conflictReloadsAndSetsNotice() async {
    let server = Server()
    await server.set(rows: [Self.row(6), Self.row(5)])
    await server.failRestore(TripRPCError(code: .failedPrecondition, message: "stale"))
    let store = TripHistoryStore(tripID: "t", client: client(server))
    let trip = await store.restore(version: 2, baseVersion: 5)
    #expect(trip == nil)
    #expect(store.notice == "This trip changed. Try again.")
    #expect(await server.calls == ["restore t 2 5", "versions t"])
    #expect(store.rows.map(\.version) == [6, 5])
    #expect(store.error == nil)
    // The retry restores against the version the reload found.
    #expect(store.headVersion(fallback: 5) == 6)
    #expect(store.baseVersion(editor: 5) == 6)
  }

  @Test func firstRestoreUsesTheEditorVersionAndOnlyAConflictRetryUsesTheHead() async {
    let server = Server()
    await server.set(rows: [Self.row(7), Self.row(5)])
    let store = TripHistoryStore(tripID: "t", client: client(server))
    await store.load()
    #expect(store.hasLoaded)
    // Another device saved 7; the editor still holds 5. The head must not leak in.
    #expect(store.headVersion(fallback: 5) == 7)
    #expect(store.baseVersion(editor: 5) == 5)
    await server.failRestore(TripRPCError(code: .failedPrecondition, message: "stale"))
    _ = await store.restore(version: 5, baseVersion: store.baseVersion(editor: 5))
    await server.failRestore(nil)
    _ = await store.restore(version: 5, baseVersion: store.baseVersion(editor: 5))
    #expect(await server.calls.filter { $0.hasPrefix("restore") } == ["restore t 5 5", "restore t 5 7"])
  }

  @Test func hasLoadedStaysFalseUntilALoadFinishes() async {
    let server = Server()
    let store = TripHistoryStore(tripID: "t", client: client(server))
    #expect(!store.hasLoaded)
    await store.load()
    #expect(store.hasLoaded)
  }

  @Test func otherFailuresAreShown() async {
    let server = Server()
    await server.failRestore(TripRPCError(code: .unavailable, message: "offline"))
    let store = TripHistoryStore(tripID: "t", client: client(server))
    #expect(await store.restore(version: 2, baseVersion: 5) == nil)
    #expect(store.error == "offline")
    #expect(store.notice == nil)
  }

  @Test func loadFailureIsShownAndKeepsRows() async {
    let server = Server()
    await server.set(rows: [Self.row(1)])
    let store = TripHistoryStore(tripID: "t", client: client(server))
    await store.load()
    await server.failVersions(TripRPCError(code: .unavailable, message: "offline"))
    await store.load()
    #expect(store.error == "offline")
    #expect(store.rows.map(\.version) == [1])
  }
}
