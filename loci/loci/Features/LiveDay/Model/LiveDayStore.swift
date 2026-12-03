import CoreLocation
import Foundation
import LociConnectProto
import Observation

/// One day of a trip as the live day screen reads it: the stops in order, the
/// route through the open ones, where it starts, how it is travelled, and what
/// each leg and the whole day cost in time and distance.
///
/// It joins the pieces that each know one thing: `ReorderQueue` (the order
/// and its saves), `OriginPolicy` (the start), `LiveRoute` (which legs), the
/// `RouteLegCache` (their directions) and MarkStop with its outbox (ticks).
/// Views read it and call its actions; nothing here draws.
@Observable @MainActor final class LiveDayStore {
  typealias Trip = Loci_Trip_TripDraft

  /// One leg as it is drawn.
  nonisolated struct Leg: Equatable, Sendable, Identifiable {
    let plan: PlannedLeg
    /// Nil while the directions are on their way.
    let route: RouteLeg?

    var id: String { plan.id }
    /// A straight estimate, or a leg to a stop whose position is doubtful.
    var isDashed: Bool { plan.isDoubtful || route?.isEstimate == true }
    var label: String? { plan.isDoubtful ? LiveRoute.doubtfulLabel : nil }
  }

  /// Moving less than this from where the first leg was computed changes nothing.
  static let refetchMeters = 75.0

  /// The order and its saves. Read `trip` rather than this, unless a view
  /// needs to know a save is in flight.
  let queue: ReorderQueue

  private(set) var dayID: String
  private(set) var mode: TravelMode
  /// The start the traveller chose; nil while the default decides.
  private(set) var chosenOrigin: OriginChoice?
  /// Where the phone is now, for the dot on the map.
  private(set) var location = LocationFix.locating
  /// Where the phone was when the first leg was last computed.
  private(set) var routeLocation = LocationFix.locating
  /// Every leg in hand, real or estimated, for every mode asked so far.
  private(set) var legs: [LegKey: RouteLeg] = [:]
  /// Set by a tick that could not reach the server, or by the app's network
  /// watcher. Reordering is off meanwhile; ticks are kept and sent later.
  private(set) var isOffline = false
  /// Apple gave no cycling route for a whole route it could walk: there are
  /// none here, so Bike is not offered and not asked about again.
  private(set) var hasNoCycling = false
  /// What the server said to the last tick: points, a finished day, badges.
  private(set) var lastMark: Loci_Gamification_MarkStopResponse?

  /// Ticks the server took on this screen, which the trip in hand may not show.
  private var confirmed: [String: LiveStopStatus] = [:]
  /// The latest tick per stop that has no answer yet.
  private var unsent: [String: StopMark] = [:]
  private var ownNotice: String?

  @ObservationIgnored private let client: TripEditClient
  @ObservationIgnored private let marks: StopMarkClient
  @ObservationIgnored private let cache: RouteLegCache
  @ObservationIgnored private let preferences: OriginStore
  @ObservationIgnored private let outbox: StopMarkOutbox
  @ObservationIgnored private let now: () -> Date
  @ObservationIgnored private var routeCount = 0
  @ObservationIgnored private var markCount = 0
  /// The route refresh in progress. Tests wait on it.
  @ObservationIgnored private(set) var routeTask: Task<Void, Never>?
  /// Ticks go out one at a time, in the order they were made.
  @ObservationIgnored private var sending: Task<Void, Never>?

  init(
    trip: Trip,
    dayID: String,
    client: TripEditClient = .live,
    marks: StopMarkClient = .live,
    cache: RouteLegCache = .shared,
    preferences: OriginStore = OriginStore(),
    outbox: StopMarkOutbox = StopMarkOutbox(),
    delay: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) },
    now: @escaping () -> Date = Date.init
  ) {
    queue = ReorderQueue(trip: trip, client: client, delay: delay)
    self.dayID = dayID
    self.client = client
    self.marks = marks
    self.cache = cache
    self.preferences = preferences
    self.outbox = outbox
    self.now = now
    let preference = preferences.preference(tripID: trip.id, dayID: dayID)
    mode = preference.mode
    chosenOrigin = preference.origin
    for mark in outbox.marks(tripID: trip.id, now: now()) { unsent[mark.stopID] = mark }
    queue.onSettled = { [weak self] in self?.scheduleRoute() }
  }

  // MARK: What the views read

  /// The trip as shown: the server's, with unsaved reorders on top.
  var trip: Trip { queue.trip }

  /// The day. Nil when the trip no longer has it.
  var model: LiveDayModel? {
    var statuses = confirmed
    for (stopID, mark) in unsent { statuses[stopID] = mark.status }
    return LiveDayModel(trip: queue.trip, dayID: dayID, statuses: statuses)
  }

  var stops: [LiveStop] { model?.stops ?? [] }

  /// Where the route starts. Its `fallback` says why, when the traveller
  /// asked for their location and did not get it.
  var origin: ResolvedOrigin? {
    guard let model else { return nil }
    return OriginPolicy.resolve(explicit: chosenOrigin, location: routeLocation, hotel: model.hotel, stops: model.stops)
  }

  /// The legs the route needs.
  var plan: [PlannedLeg] { LiveRoute.legs(origin: origin, stops: stops) }

  /// The route in the selected mode, leg by leg.
  var route: [Leg] { plan.map { Leg(plan: $0, route: legs[$0.key(mode)]) } }

  /// The day's time and distance in a mode. Nil until every leg has answered,
  /// and when there is no route.
  func totals(for mode: TravelMode) -> RouteTotals? {
    let plan = plan
    let answered = plan.compactMap { legs[$0.key(mode)] }
    guard !plan.isEmpty, answered.count == plan.count else { return nil }
    return RouteTotals(answered)
  }

  /// The modes offered. Bike is left out where Apple has no cycling routes.
  var modes: [TravelMode] { TravelMode.allCases.filter { $0 != .bike || !hasNoCycling } }

  /// Only the owner ticks and reorders.
  var canEdit: Bool { queue.canEdit }

  var canReorder: Bool { canEdit && !isOffline }

  /// Shown once: a save or a tick that did not stick.
  var notice: String? { ownNotice ?? queue.notice }

  func clearNotice() {
    ownNotice = nil
    queue.notice = nil
  }

  /// Call when the screen appears: draws the first route and sends any ticks
  /// kept from an earlier run. Nothing is fetched before this.
  func start() async {
    scheduleRoute()
    await flushTicks()
  }

  // MARK: Day, mode and start

  /// Shows another day of the trip, with the start and mode chosen for it.
  func select(dayID: String) {
    guard dayID != self.dayID, queue.trip.days.contains(where: { $0.id == dayID }) else { return }
    self.dayID = dayID
    let preference = preferences.preference(tripID: queue.server.id, dayID: dayID)
    mode = preference.mode == .bike && hasNoCycling ? .walk : preference.mode
    chosenOrigin = preference.origin
    scheduleRoute()
  }

  func setMode(_ mode: TravelMode) {
    guard mode != self.mode else { return }
    self.mode = mode
    savePreference()
    scheduleRoute()
  }

  /// An explicit start; nil goes back to the default.
  func setOrigin(_ choice: OriginChoice?) {
    guard choice != chosenOrigin else { return }
    chosenOrigin = choice
    savePreference()
    scheduleRoute()
  }

  /// A location fix, or the lack of one. The route looks again only once the
  /// phone is 75 m from where its first leg was computed.
  func updateLocation(_ fix: LocationFix) {
    location = fix
    guard fix != routeLocation else { return }
    if let was = routeLocation.coordinate, let here = fix.coordinate, RouteEstimate.haversine(was, here) < Self.refetchMeters { return }
    routeLocation = fix
    scheduleRoute()
  }

  /// From the app's network watcher. Back online sends the kept ticks.
  func setOffline(_ offline: Bool) {
    guard offline != isOffline else { return }
    isOffline = offline
    guard !offline else { return }
    scheduleRoute()
    Task { await self.flushTicks() }
  }

  // MARK: Order

  /// A stop let go at `toIndex` of the day's list, counted with it lifted out.
  func drop(stopID: String, toIndex: Int) {
    guard canReorder else { return }
    queue.drop(stopID: stopID, toIndex: toIndex, dayID: dayID)
    scheduleRoute()
  }

  /// SwiftUI's `onMove`.
  func move(fromOffsets source: IndexSet, toOffset destination: Int) {
    let stops = stops
    guard let from = source.first, stops.indices.contains(from) else { return }
    drop(stopID: stops[from].id, toIndex: destination > from ? destination - 1 : destination)
  }

  /// The stops still to see, in order: the rows that can be dragged. Done
  /// and skipped stops are folded away above them.
  var openStops: [LiveStop] { stops.filter { $0.status == .open } }

  /// Done and skipped stops, in the day's order.
  var foldedStops: [LiveStop] { stops.filter { $0.status != .open } }

  /// A stop let go at `toIndex` of the open stops, counted with it lifted
  /// out. The whole day's order is what is saved: the stop goes right after
  /// the open stop it now follows, and the folded ones stay put.
  func dropAmongOpen(stopID: String, toIndex: Int) {
    let ids = stops.map(\.id)
    guard let index = TripOrder.indexAmongAll(dropping: stopID, atOpenIndex: toIndex, open: openStops.map(\.id), in: ids) else { return }
    drop(stopID: stopID, toIndex: index)
  }

  /// SwiftUI's `onMove` over the open stops.
  func moveOpen(fromOffsets source: IndexSet, toOffset destination: Int) {
    let open = openStops
    guard let from = source.first, open.indices.contains(from) else { return }
    dropAmongOpen(stopID: open[from].id, toIndex: destination > from ? destination - 1 : destination)
  }

  /// To the end of another day.
  func moveStop(_ stopID: String, toDayID: String) {
    guard canReorder, let target = TripOrder.stopIDs(dayID: toDayID, in: queue.trip) else { return }
    queue.move(stopID: stopID, toDayID: toDayID, toIndex: target.count)
    scheduleRoute()
  }

  /// Takes a stop off the day. It goes out in the same queue as the
  /// reorders, after them. A tick still waiting for it is dropped.
  func remove(stopID: String) {
    guard canReorder, stops.contains(where: { $0.id == stopID }) else { return }
    if let mark = unsent.removeValue(forKey: stopID) { outbox.remove(mark) }
    queue.remove(stopID: stopID)
    scheduleRoute()
  }

  /// Adds a stop to the day shown, after `afterStopID` or at the end.
  func add(_ stop: Loci_Trip_TripStop, afterStopID: String? = nil) {
    guard canReorder else { return }
    queue.add(stop, dayID: dayID, afterStopID: afterStopID)
    scheduleRoute()
  }

  /// Leaving the screen: a save still waiting goes now.
  func leave() async { await queue.flush() }

  /// Reads the trip again. Unsaved reorders and unsent ticks stay on top. A
  /// trip that comes back also ends "offline" and sends the kept ticks.
  func reload() async {
    let marksBefore = markCount
    guard let fresh = try? await client.trip(queue.server.id) else { return }
    queue.adopt(fresh)
    // The server answered, so the phone is not offline after all.
    isOffline = false
    // The trip now carries the ticks made here, unless one was answered
    // while it was being read.
    if marksBefore == markCount { confirmed = [:] }
    scheduleRoute()
    await flushTicks()
  }

  // MARK: Ticks

  /// Marks a stop open, done or skipped. The screen changes at once. Offline,
  /// the tick is kept and sent later; refused, it is taken back and said.
  func mark(stopID: String, _ status: LiveStopStatus, at location: CLLocation? = nil) async {
    guard canEdit, !ReorderQueue.isBeingAdded(stopID), let stop = stops.first(where: { $0.id == stopID }), stop.status != status
    else { return }
    let mark = StopMark(
      tripID: queue.server.id,
      dayID: dayID,
      stopID: stopID,
      status: status,
      markedAt: now(),
      fix: location.map(StopMark.Fix.init)
    )
    unsent[stopID] = mark
    // Kept on the phone from the moment it is set, so an app killed before
    // the answer does not lose it.
    outbox.put(mark)
    scheduleRoute()
    await enqueue { await self.send(mark, name: stop.name) }
  }

  /// Sends the ticks kept while offline.
  func flushTicks() async {
    await enqueue { await self.sendKept() }
  }

  private func enqueue(_ work: @escaping () async -> Void) async {
    let previous = sending
    let task = Task {
      await previous?.value
      await work()
    }
    sending = task
    await task.value
  }

  private func send(_ mark: StopMark, name: String) async {
    // A later tick on the same stop took this one's place.
    guard unsent[mark.stopID] == mark else { return }
    do {
      let response = try await marks.mark(mark)
      markCount += 1
      outbox.remove(mark)
      confirmed[mark.stopID] = mark.status
      if unsent[mark.stopID] == mark { unsent[mark.stopID] = nil }
      lastMark = response
      isOffline = false
      await sendKept()
    } catch {
      switch StopMarkFailure(error) {
      case .offline:
        // Already in the outbox; it goes out with the next flush.
        isOffline = true
      case .refused:
        outbox.remove(mark)
        takeBack(mark, name: name)
      }
    }
  }

  private func sendKept() async {
    let tripID = queue.server.id
    guard !outbox.marks(tripID: tripID, now: now()).isEmpty else { return }
    let result = await outbox.flush(tripID: tripID, using: marks)
    for answered in result.sent {
      let mark = answered.mark
      markCount += 1
      confirmed[mark.stopID] = mark.status
      if unsent[mark.stopID] == mark { unsent[mark.stopID] = nil }
      // A tick made while another was in flight is answered here, not in
      // its own `send`: its points and finished day must not be lost.
      lastMark = answered.response
    }
    for mark in result.refused {
      takeBack(mark, name: stops.first { $0.id == mark.stopID }?.name ?? "")
    }
    isOffline = result.isOffline
  }

  private func takeBack(_ mark: StopMark, name: String) {
    guard unsent[mark.stopID] == mark else { return }
    unsent[mark.stopID] = nil
    ownNotice =
      name.isEmpty
      ? String(localized: "Couldn't update that stop. It is back as it was.")
      : String(localized: "Couldn't update \(name). It is back as it was.")
    scheduleRoute()
  }

  // MARK: Route

  /// Looks at the route again, soon. Legs already answered come from the
  /// cache, so a reorder fetches only the legs it changed.
  func scheduleRoute() {
    routeTask = Task { await self.refreshRoute() }
  }

  /// Fetches the legs the route needs: the selected mode first, all its legs
  /// at once; then the other modes for their totals, one mode and one leg at
  /// a time, so the selected mode is never kept waiting behind them.
  func refreshRoute() async {
    routeCount += 1
    let mine = routeCount
    let plan = plan
    let selected = mode
    let wanted = Set(plan.flatMap { leg in TravelMode.allCases.map { leg.key($0) } })
    legs = legs.filter { wanted.contains($0.key) }

    await withTaskGroup(of: (LegKey, RouteLeg).self) { group in
      for leg in plan where needsFetch(leg.key(selected)) {
        group.addTask { [cache] in
          (leg.key(selected), await cache.leg(from: leg.from.coordinate, to: leg.to.coordinate, mode: selected))
        }
      }
      for await (key, leg) in group where mine == routeCount {
        legs[key] = leg
      }
    }

    for other in TravelMode.allCases where other != selected && !(other == .bike && hasNoCycling) {
      for leg in plan where needsFetch(leg.key(other)) {
        guard mine == routeCount else { return }
        let answer = await cache.leg(from: leg.from.coordinate, to: leg.to.coordinate, mode: other)
        guard mine == routeCount else { return }
        legs[leg.key(other)] = answer
      }
    }
    guard mine == routeCount, !hasNoCycling, Self.cyclingIsMissing(plan: plan, legs: legs) else { return }
    hasNoCycling = true
    // A day kept on Bike from somewhere that had it.
    if mode == .bike {
      mode = .walk
      scheduleRoute()
    }
  }

  /// Every bike leg came back as an estimate while the same legs could be
  /// walked for real. An offline phone has no real walking legs either, so
  /// it never reads as "no cycling here".
  nonisolated static func cyclingIsMissing(plan: [PlannedLeg], legs: [LegKey: RouteLeg]) -> Bool {
    guard !plan.isEmpty else { return false }
    return plan.allSatisfy { leg in
      guard let bike = legs[leg.key(.bike)], let walk = legs[leg.key(.walk)] else { return false }
      return bike.isEstimate && !walk.isEstimate
    }
  }

  /// Missing, or an estimate worth asking about again.
  private func needsFetch(_ key: LegKey) -> Bool { legs[key]?.isEstimate != false }

  // MARK: Hand-off

  /// The stops still to reach, in order: what a maps app is handed.
  var destinations: [LiveStop] { LiveRoute.destinations(origin: origin, stops: stops) }

  func googleLink(surface: MapsHandoff.Surface) -> MapsHandoff.GoogleLink? {
    MapsHandoff.google(origin: origin, stops: destinations, mode: mode, surface: surface)
  }

  func appleRoute() -> MapsHandoff.AppleRoute? {
    MapsHandoff.apple(origin: origin, stops: destinations, mode: mode)
  }

  private func savePreference() {
    preferences.save(LiveDayPreference(origin: chosenOrigin, mode: mode), tripID: queue.server.id, dayID: dayID, now: now())
  }
}
