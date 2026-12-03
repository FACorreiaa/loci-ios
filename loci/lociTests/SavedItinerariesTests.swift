import Connect
import Foundation
import LociConnectProto
import SwiftProtobuf
import Testing

@testable import loci

@MainActor struct SavedItinerariesTests {
  private nonisolated static func bookmark(
    _ id: String,
    title: String = "Some saved plan",
    session: String? = nil
  ) -> Loci_Itinerary_UserSavedItinerary {
    var bookmark = Loci_Itinerary_UserSavedItinerary()
    bookmark.id = id
    bookmark.title = title
    if let session { bookmark.sessionID = session }
    return bookmark
  }

  private nonisolated static func trip(
    _ id: String,
    title: String = "A trip",
    source: String? = nil,
    citySessions: [String] = []
  ) -> Loci_Trip_TripDraft {
    var trip = Loci_Trip_TripDraft()
    trip.id = id
    trip.title = title
    trip.savedAt.seconds = 1
    if let source { trip.sourceSessionID = source }
    trip.cities = citySessions.map {
      var city = Loci_Trip_TripCity()
      city.sessionID = $0
      return city
    }
    return trip
  }

  @Test func rule1DropsBookmarkWithTripID() {
    let older = SavedItineraries.older(
      bookmarks: [Self.bookmark("t1"), Self.bookmark("b2")],
      kept: [Self.trip("t1")],
      deleted: []
    )
    #expect(older.map(\.id) == ["b2"])
  }

  @Test func rule2DropsBySourceSession() {
    let older = SavedItineraries.older(
      bookmarks: [Self.bookmark("b1", session: "s1"), Self.bookmark("b2", session: "s2")],
      kept: [Self.trip("t1", source: "s1")],
      deleted: []
    )
    #expect(older.map(\.id) == ["b2"])
  }

  @Test func rule2DropsByMultiCitySession() {
    let older = SavedItineraries.older(
      bookmarks: [Self.bookmark("b1", session: "s2"), Self.bookmark("b2", session: "s9")],
      kept: [Self.trip("t1", source: "s1", citySessions: ["s1", "s2"])],
      deleted: []
    )
    #expect(older.map(\.id) == ["b2"])
  }

  @Test func rule4DropsSessionlessByNormalisedTitle() {
    let older = SavedItineraries.older(
      bookmarks: [
        Self.bookmark("b1", title: "  Weekend   in LISBON "),
        Self.bookmark("b2", title: "Weekend in Lisbon", session: "other"),
        Self.bookmark("b3", title: "Weekend in Porto"),
      ],
      kept: [Self.trip("t1", title: "weekend in lisbon")],
      deleted: []
    )
    // b2 has a session of its own, so the title rule does not apply to it.
    #expect(older.map(\.id) == ["b2", "b3"])
  }

  @Test func deletedTripsBookmarkStaysHidden() {
    let older = SavedItineraries.older(
      bookmarks: [
        Self.bookmark("b1", session: "s1"),
        Self.bookmark("b2", title: "Gone trip"),
        Self.bookmark("t3"),
        Self.bookmark("b4"),
      ],
      kept: [],
      deleted: [Self.trip("t3"), Self.trip("t9", title: "gone trip", source: "s1")]
    )
    #expect(older.map(\.id) == ["b4"])
  }

  @Test func draftsHideByIDAndSessionButNeverByTitle() {
    let older = SavedItineraries.older(
      bookmarks: [Self.bookmark("t1"), Self.bookmark("b2", session: "s2"), Self.bookmark("b3", title: "Draft title")],
      kept: [],
      deleted: [],
      drafts: [Self.trip("t1"), Self.trip("d2", source: "s2"), Self.trip("d3", title: "Draft title")]
    )
    #expect(older.map(\.id) == ["b3"])
  }

  @Test func unmatchedBookmarkIsOlder() {
    let bookmarks = [Self.bookmark("b1", title: "Alpha", session: "s1"), Self.bookmark("b2", title: "Beta")]
    let older = SavedItineraries.older(
      bookmarks: bookmarks,
      kept: [Self.trip("t1", title: "Gamma", source: "s9")],
      deleted: []
    )
    #expect(older.map(\.id) == ["b1", "b2"])
  }

  // MARK: Model

  /// `probed: false` leaves a signed-in store unprobed (`.unknown`) until
  /// something calls `refresh()`; `keptError` fails the kept list.
  private func model(
    support: TripTrackingSupport,
    kept: [Loci_Trip_TripDraft] = [],
    deleted: [Loci_Trip_TripDraft] = [],
    keptError: TripRPCError? = nil,
    probed: Bool = true,
    cache: LocalCache? = nil
  ) async -> (SavedTripsModel, TripTrackingStore) {
    let cache = cache ?? LocalCache(root: FileManager.default.temporaryDirectory.appending(path: "loci-cache-\(UUID().uuidString)"))
    let tracking = TripTrackingStore(
      probe: { () async throws(TripRPCError) in
        if support == .old { throw TripRPCError(code: .unimplemented, message: "x") }
      },
      isSignedIn: { !probed || support != .unknown }
    )
    if probed { await tracking.refresh() }
    let client = TripTrackingClient(
      list: { filter, include throws(TripRPCError) in
        #expect(!include || filter == .unspecified)
        if filter == .kept, let keptError { throw keptError }
        switch filter {
        case .kept: return kept
        case .deleted: return deleted
        default: return []
        }
      },
      get: { _ throws(TripRPCError) in throw TripRPCError(code: nil, message: "unused") },
      setKept: { _, _ throws(TripRPCError) in throw TripRPCError(code: nil, message: "unused") },
      rename: { _, _, _ throws(TripRPCError) in throw TripRPCError(code: nil, message: "unused") },
      delete: { _ throws(TripRPCError) in },
      restoreDeleted: { _ throws(TripRPCError) in throw TripRPCError(code: nil, message: "unused") },
      addDay: { _, _, _ throws(TripRPCError) in throw TripRPCError(code: nil, message: "unused") },
      removeDay: { _, _, _ throws(TripRPCError) in throw TripRPCError(code: nil, message: "unused") },
      setStopNote: { _, _, _, _ throws(TripRPCError) in throw TripRPCError(code: nil, message: "unused") },
      versions: { _ throws(TripRPCError) in [] },
      restoreVersion: { _, _, _ throws(TripRPCError) in throw TripRPCError(code: nil, message: "unused") },
      copy: { _ throws(TripRPCError) in throw TripRPCError(code: nil, message: "unused") }
    )
    return (SavedTripsModel(client: client, tracking: tracking, cache: cache), tracking)
  }

  @Test func newServerListsKeptAndHidesTwins() async {
    let (model, _) = await model(support: .new, kept: [Self.trip("t1")])
    await model.load()
    let bookmarks = [Self.bookmark("t1"), Self.bookmark("b2")]
    #expect(model.keptTrips.map(\.id) == ["t1"])
    #expect(model.older(bookmarks).map(\.id) == ["b2"])
  }

  @Test func oldServerShowsBookmarksUnchanged() async {
    let (model, _) = await model(support: .old, kept: [Self.trip("t1")])
    await model.load()
    let bookmarks = [Self.bookmark("t1"), Self.bookmark("b2")]
    #expect(model.keptTrips.isEmpty)
    #expect(model.older(bookmarks).map(\.id) == ["t1", "b2"])
  }

  @Test func flipToOldShowsBookmarksNotEmpty() async {
    let (model, tracking) = await model(support: .new, kept: [Self.trip("t1")])
    await model.load()
    let bookmarks = [Self.bookmark("t1")]
    #expect(model.older(bookmarks).isEmpty)
    tracking.noteUnimplemented()
    #expect(model.keptTrips.isEmpty)
    #expect(model.older(bookmarks).map(\.id) == ["t1"])
  }

  @Test func failedKeptListWithNoCopyIsAFailureNotAnEmptyList() async {
    let (model, _) = await model(support: .new, keptError: TripRPCError(code: .internalError, message: "boom"))
    await model.load()
    #expect(model.keptTrips.isEmpty)
    #expect(model.failure != nil)
  }

  @Test func failedKeptListWithACopyIsNoFailure() async throws {
    let cache = LocalCache(root: FileManager.default.temporaryDirectory.appending(path: "loci-cache-\(UUID().uuidString)"))
    try await TripListCache.store([Self.trip("t1")], filter: .kept, includeMember: false, cache: cache)
    let (model, _) = await model(support: .new, keptError: TripRPCError(code: .unavailable, message: "offline"), cache: cache)
    await model.load()
    #expect(model.keptTrips.map(\.id) == ["t1"])
    #expect(model.failure == nil)
  }

  @Test func unimplementedKeptListIsNoFailureAndShowsBookmarks() async {
    let (model, _) = await model(support: .new, keptError: TripRPCError(code: .unimplemented, message: "old"))
    await model.load()
    #expect(!model.showsTrips)
    #expect(model.failure == nil)
    #expect(model.older([Self.bookmark("b1")]).map(\.id) == ["b1"])
  }

  @Test func unknownSupportProbesBeforeLoading() async {
    let (model, tracking) = await model(support: .new, kept: [Self.trip("t1")], probed: false)
    #expect(tracking.support == .unknown)
    await model.load()
    #expect(tracking.support == .new)
    #expect(model.keptTrips.map(\.id) == ["t1"])
  }

  /// Serves the first kept-list call late with an old answer, the second at once with a new one.
  private actor Staggered {
    private var calls = 0
    private var released = false

    func next() async -> Int {
      calls += 1
      let mine = calls
      if mine == 1 { while !released { try? await Task.sleep(for: .milliseconds(5)) } }
      return mine
    }

    func release() { released = true }

    var count: Int { calls }
  }

  @Test func supersededLoadDoesNotOverwriteNewerResult() async throws {
    let cache = LocalCache(root: FileManager.default.temporaryDirectory.appending(path: "loci-cache-\(UUID().uuidString)"))
    let tracking = TripTrackingStore(probe: { () async throws(TripRPCError) in }, isSignedIn: { true })
    await tracking.refresh()
    let staggered = Staggered()
    let client = TripTrackingClient(
      list: { filter, _ throws(TripRPCError) in
        guard filter == .kept else { return [] }
        return await staggered.next() == 1 ? [Self.trip("old")] : [Self.trip("new")]
      },
      get: { _ throws(TripRPCError) in throw TripRPCError(code: nil, message: "unused") },
      setKept: { _, _ throws(TripRPCError) in throw TripRPCError(code: nil, message: "unused") },
      rename: { _, _, _ throws(TripRPCError) in throw TripRPCError(code: nil, message: "unused") },
      delete: { _ throws(TripRPCError) in },
      restoreDeleted: { _ throws(TripRPCError) in throw TripRPCError(code: nil, message: "unused") },
      addDay: { _, _, _ throws(TripRPCError) in throw TripRPCError(code: nil, message: "unused") },
      removeDay: { _, _, _ throws(TripRPCError) in throw TripRPCError(code: nil, message: "unused") },
      setStopNote: { _, _, _, _ throws(TripRPCError) in throw TripRPCError(code: nil, message: "unused") },
      versions: { _ throws(TripRPCError) in [] },
      restoreVersion: { _, _, _ throws(TripRPCError) in throw TripRPCError(code: nil, message: "unused") },
      copy: { _ throws(TripRPCError) in throw TripRPCError(code: nil, message: "unused") }
    )
    let model = SavedTripsModel(client: client, tracking: tracking, cache: cache)
    let older = Task { await model.load() }
    while await staggered.count < 1 { try await Task.sleep(for: .milliseconds(5)) }
    await model.load()
    #expect(model.kept.map(\.id) == ["new"])
    await staggered.release()
    await older.value
    #expect(model.kept.map(\.id) == ["new"])
  }
}
