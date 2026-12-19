import Connect
import CoreLocation
import Foundation
import LociConnectProto
import SwiftProtobuf

/// The Discover place hero's state (web: usePlaceBrief + place-source). Loads
/// the place the traveller is about, paints the phone's last copy for that
/// place at once, then the server's. Never asks for location on load: the
/// device tier is used only when permission is already there.
@MainActor @Observable
final class PlaceBriefModel {
  /// Everything that leaves the process, injected so tests run without a
  /// session, a location or a network.
  struct Dependencies {
    var isAuthorized: @Sendable () -> Bool
    /// A fix without a prompt; nil without permission or within the timeout.
    var locate: @Sendable () async -> CLLocationCoordinate2D?
    /// Asks for permission (a tap on "Use my location"), then a fix.
    var requestLocation: @Sendable () async -> CLLocationCoordinate2D?
    var profile: @Sendable () async -> (city: String, country: String)?
    var brief: @Sendable (Loci_Localcontext_GetPlaceBriefRequest) async -> PlaceCall<Loci_Localcontext_PlaceBrief>
    var highlights: @Sendable (String) async -> PlaceCall<[Loci_Localcontext_PlaceHighlight]>
    var cache: LocalCache

    static let live = Dependencies(
      isAuthorized: { SharedFix.isAuthorized },
      locate: { await SharedFix.shared.coordinate() },
      requestLocation: { try? await CurrentLocation.fetch(timeout: .seconds(15)) },
      profile: {
        let response = await withAuthRetry { await SettingsClients.user.getUserProfile(request: .init(), headers: [:]) }
        guard let profile = response.message?.profile else { return nil }
        return (profile.city, profile.country)
      },
      brief: { await LocalContextAPI.placeBrief($0) },
      highlights: { await LocalContextAPI.placeHighlights(cityID: $0) },
      cache: .shared
    )
  }

  /// A cached "now" older than this is not shown as now.
  static let currentMaxAge: TimeInterval = 3 * 60 * 60

  private(set) var source: PlaceSource = .nowhere
  private(set) var brief: Loci_Localcontext_PlaceBrief?
  /// When `brief` was fetched: the server's copy is fresh, a cached one may not be.
  private(set) var fetchedAt: Date?
  private(set) var highlights: [Loci_Localcontext_PlaceHighlight] = []
  /// The server has the hero switched off: Discover keeps its old layout.
  private(set) var isOff = false
  /// A place was looked for and none found: the hero asks for location.
  private(set) var needsPlace = false
  private(set) var isLocating = false
  /// The fix for bearings on highlights, in the device tier only.
  private(set) var deviceFix: CLLocationCoordinate2D?

  private let dependencies: Dependencies
  /// Bumped by every load, so an older load's answer never lands over a newer one.
  private var generation = 0

  init(dependencies: Dependencies = .live) {
    self.dependencies = dependencies
  }

  /// Shown when there is a brief and the server has not switched the hero off.
  var showsHero: Bool { brief != nil && !isOff }

  /// The temperature now, unless the copy is too old to call it now.
  func current(at now: Date = Date()) -> Loci_Localcontext_CurrentConditions? {
    guard let brief, brief.hasCurrent else { return nil }
    let asOf = brief.current.hasAsOf ? brief.current.asOf.date : fetchedAt
    guard let asOf, now.timeIntervalSince(asOf) < Self.currentMaxAge else { return nil }
    return brief.current
  }

  func load(today: TodayFirst?, continueTrip: ContinueTrip?) async {
    generation += 1
    let run = generation
    let fix = dependencies.isAuthorized() ? await dependencies.locate() : nil
    var picked = PlaceSource.pick(device: fix, today: today, continueTrip: continueTrip, profile: nil)
    // The profile is fetched only when location and trips both missed.
    if picked == .nowhere, let profile = await dependencies.profile() {
      picked = PlaceSource.pick(device: nil, today: nil, continueTrip: nil, profile: profile)
    }
    guard run == generation else { return }
    await show(picked, fix: fix, run: run)
  }

  /// After the trips list refreshes from the server: loads again only when
  /// the trip tier now names another place. A device fix outranks trips.
  func reloadForTrips(today: TodayFirst?, continueTrip: ContinueTrip?) async {
    guard !source.isDevice else { return }
    let trip = PlaceSource.fromTrips(today: today, continueTrip: continueTrip)
    let fromTrip = if case .trip = source { true } else { false }
    if let trip, trip != source {
      await load(today: today, continueTrip: continueTrip)
    } else if trip == nil, fromTrip {
      await load(today: today, continueTrip: continueTrip)
    }
  }

  /// "Use my location": the one place that may raise the permission prompt.
  func locate(today: TodayFirst?, continueTrip: ContinueTrip?) async {
    isLocating = true
    defer { isLocating = false }
    generation += 1
    let run = generation
    guard let fix = await dependencies.requestLocation(), run == generation else { return }
    await show(PlaceSource.pick(device: fix, today: today, continueTrip: continueTrip, profile: nil), fix: fix, run: run)
  }

  private func show(_ picked: PlaceSource, fix: CLLocationCoordinate2D?, run: Int) async {
    let changed = picked != source
    source = picked
    deviceFix = picked.isDevice ? fix : nil
    guard let request = picked.request() else {
      brief = nil
      highlights = []
      needsPlace = true
      return
    }
    needsPlace = false
    if changed {
      // The phone's copy for this place first, so the hero paints at once.
      let copy = await dependencies.cache.get(Loci_Localcontext_PlaceBrief.self, kind: .placeBrief, id: picked.key)
      guard run == generation else { return }
      brief = copy?.value
      fetchedAt = copy?.fetchedAt
      highlights = []
    }
    let answer = await dependencies.brief(request)
    guard run == generation else { return }
    switch answer {
    case .ok(let fresh):
      isOff = false
      brief = fresh
      fetchedAt = Date()
      try? await dependencies.cache.put(fresh, kind: .placeBrief, id: picked.key)
      await loadHighlights(cityID: fresh.city.id, run: run)
    case .off:
      // Switched off: drop the copy too, or it would keep painting.
      isOff = true
      brief = nil
      highlights = []
      await dependencies.cache.remove(kind: .placeBrief, id: picked.key)
    case .notFound, .failed:
      // Offline or a bad answer: the phone's copy stays; without one, no hero.
      if brief == nil { highlights = [] }
    }
  }

  private func loadHighlights(cityID: String, run: Int) async {
    guard !cityID.isEmpty else {
      highlights = []
      return
    }
    let answer = await dependencies.highlights(cityID)
    guard run == generation else { return }
    if case .ok(let list) = answer { highlights = list }
  }
}
