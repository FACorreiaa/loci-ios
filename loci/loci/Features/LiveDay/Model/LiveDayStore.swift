import CoreLocation
import Foundation
import LociConnectProto
import Observation
import SwiftProtobuf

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
  /// And moving asks for that leg no more often than this.
  static let refetchSeconds: TimeInterval = 30

  /// A reading this old still says where the phone is at a tick: it stands
  /// still at a stop, and CoreLocation is quiet while it does.
  static let freshFix: TimeInterval = 5 * 60

  static let signedOutNotice = String(localized: "Sign in again to tick stops off.")

  /// The wait before kept ticks are tried again: 5 s, doubled each time they
  /// cannot be sent, up to 5 minutes.
  nonisolated static func retryPause(after tries: Int) -> Duration { .seconds(min(5 * pow(2, Double(min(tries, 10))), 300)) }

  /// The order and its saves. Read `trip` rather than this, unless a view
  /// needs to know a save is in flight.
  let queue: ReorderQueue

  private(set) var dayID: String
  /// Where the day was in the trip, for when it is gone.
  @ObservationIgnored private var dayNumber: Int32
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

  /// The route each mode that is not selected has its total for. Moving
  /// changes the selected mode's route alone, so the others keep theirs until
  /// the day changes or they are picked.
  private var totalsPlan: [TravelMode: [PlannedLeg]] = [:]
  /// Ticks the server took on this screen, which the trip in hand may not show.
  private var confirmed: [String: LiveStopStatus] = [:]
  /// The latest tick per stop that has no answer yet: what the outbox has for
  /// this account and trip.
  private var unsent: [String: StopMark] = [:]
  private var ownNotice: String?
  /// The last order the server suggested; `suggestion` says if it still
  /// holds. Best order's own (LiveDayStore+Order).
  var heldSuggestion: OrderSuggestion?
  /// A suggested order is being asked for.
  var isSuggesting = false
  /// The search's other places, on the map or not (LiveDayStore+Places).
  let places: LiveDayPlaces

  @ObservationIgnored private let client: TripEditClient
  @ObservationIgnored private let marks: StopMarkClient
  @ObservationIgnored private let cache: RouteLegCache
  @ObservationIgnored private let preferences: OriginStore
  @ObservationIgnored private let outbox: StopMarkOutbox
  /// The stops whose visit the server filed with the tick: arrivals there
  /// send no RecordVisit.
  @ObservationIgnored private let ledger: StopVisitLedger
  @ObservationIgnored let orders: StopOrderClient
  /// Whether the server has locks and suggested orders.
  @ObservationIgnored let capability: StopOrderCapability
  /// The account signed in now.
  @ObservationIgnored private let accountID: () -> String
  /// The waits that are not a save's: tries and refetches put off.
  @ObservationIgnored private let pause: @Sendable (Duration) async -> Void
  @ObservationIgnored private let now: () -> Date
  /// The screen is up: what was put off is tried again by itself.
  @ObservationIgnored private var isShowing = false
  /// The phone's last reading, for a tick made now.
  @ObservationIgnored private var phone: CLLocation?
  @ObservationIgnored private var hasStarted = false
  @ObservationIgnored private var routeCount = 0
  @ObservationIgnored private var markCount = 0
  /// The route refresh in progress. Tests wait on it.
  @ObservationIgnored private(set) var routeTask: Task<Void, Never>?
  /// The first leg on its way to where the phone has moved. Tests wait on it.
  @ObservationIgnored private(set) var followTask: Task<Void, Never>?
  @ObservationIgnored private var followedAt = Date.distantPast
  /// Called when the server took a tick.
  @ObservationIgnored var onMarked: (() -> Void)?
  /// Called once for every tick the server answered, a flushed one included: its chip.
  @ObservationIgnored private let celebrate: @MainActor (TickAnswer) -> Void
  /// A route asked for again once the directions provider allows it.
  @ObservationIgnored private var throttleTask: Task<Void, Never>?
  /// Kept ticks, or a trip that could not be read, tried again.
  @ObservationIgnored private var retryTask: Task<Void, Never>?
  @ObservationIgnored private var retryCount = 0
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
    ledger: StopVisitLedger = StopVisitLedger(),
    orders: StopOrderClient = .live,
    capability: StopOrderCapability = .shared,
    places: DayPlacesLoader = .live,
    accountID: @escaping () -> String = { AuthSessionManager.shared.currentUserID ?? "" },
    delay: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) },
    pause: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) },
    now: @escaping () -> Date = Date.init,
    celebrate: @escaping @MainActor (TickAnswer) -> Void = { _ in }
  ) {
    queue = ReorderQueue(trip: trip, client: client, delay: delay)
    self.dayID = dayID
    dayNumber = trip.days.first { $0.id == dayID }?.dayNumber ?? 1
    self.client = client
    self.marks = marks
    self.cache = cache
    self.preferences = preferences
    self.outbox = outbox
    self.ledger = ledger
    self.orders = orders
    self.capability = capability
    self.places = LiveDayPlaces(loader: places)
    self.accountID = accountID
    self.pause = pause
    self.now = now
    self.celebrate = celebrate
    let preference = preferences.preference(tripID: trip.id, dayID: dayID)
    mode = preference.mode
    chosenOrigin = preference.origin
    readKept()
    queue.onSettled = { [weak self] in
      self?.keepADay()
      self?.scheduleRoute()
    }
    queue.onUnimplemented = { [weak capability] in capability?.noteUnimplemented() }
  }

  // MARK: What the views read

  /// The trip as shown: the server's, with unsaved reorders on top.
  var trip: Trip { queue.trip }

  /// The day. Nil when the trip no longer has it.
  var model: LiveDayModel? { LiveDayModel(trip: queue.trip, dayID: dayID, statuses: shownStatuses) }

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
    let plan = mode == self.mode ? plan : totalsPlan[mode] ?? plan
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

  /// Shows a notice of the store's own, once.
  func say(_ notice: String) { ownNotice = notice }

  func clearNotice() {
    ownNotice = nil
    queue.notice = nil
  }

  /// Call when the screen appears: draws the first route and sends any ticks
  /// kept from an earlier run. Nothing is fetched before this. Coming back to
  /// the screen reads the trip again, which another screen may have changed.
  func start() async {
    isShowing = true
    guard !hasStarted else {
      await reload()
      return
    }
    hasStarted = true
    scheduleRoute()
    // Locks and Best order are the owner's; the question wants an account.
    if canEdit, !accountID().isEmpty {
      Task { [capability, orders] in await capability.refresh(using: orders) }
    }
    await flushTicks()
    scheduleRetry()
  }

  // MARK: Day, mode and start

  /// Shows another day of the trip, with the start and mode chosen for it.
  func select(dayID: String) {
    guard dayID != self.dayID, queue.trip.days.contains(where: { $0.id == dayID }) else { return }
    self.dayID = dayID
    dayNumber = queue.trip.days.first { $0.id == dayID }?.dayNumber ?? dayNumber
    let preference = preferences.preference(tripID: queue.server.id, dayID: dayID)
    mode = preference.mode == .bike && hasNoCycling ? .walk : preference.mode
    chosenOrigin = preference.origin
    scheduleRoute()
  }

  func setMode(_ mode: TravelMode) {
    guard mode != self.mode else { return }
    // The mode left keeps the total it shows; the one picked is looked at again.
    totalsPlan[self.mode] = plan
    self.mode = mode
    savePreference()
    routeTask = Task { await self.refreshRoute() }
  }

  /// An explicit start; nil goes back to the default.
  func setOrigin(_ choice: OriginChoice?) {
    guard choice != chosenOrigin else { return }
    chosenOrigin = choice
    savePreference()
    scheduleRoute()
  }

  /// A location fix, or the lack of one. The first one draws the route; after
  /// that only its first leg follows the phone (`follow`).
  func updateLocation(_ fix: LocationFix, reading: CLLocation? = nil) {
    phone = reading
    location = fix
    guard fix != routeLocation else { return }
    guard routeLocation.coordinate != nil, fix.coordinate != nil else {
      routeLocation = fix
      followedAt = now()
      scheduleRoute()
      return
    }
    follow()
  }

  /// The route's first leg follows the phone: once it is 75 m from where that
  /// leg was computed, at most every 30 s, and in the selected mode only.
  private func follow() {
    guard followTask == nil, let was = routeLocation.coordinate, let here = location.coordinate,
      RouteEstimate.haversine(was, here) >= Self.refetchMeters
    else { return }
    let wait = Self.refetchSeconds - now().timeIntervalSince(followedAt)
    followTask = Task {
      if wait > 0 { await pause(.seconds(wait)) }
      guard !Task.isCancelled else { return }
      await refetchFirstLeg()
      guard !Task.isCancelled else { return }
      followTask = nil
      // It kept moving meanwhile, and may stand still now: no other fix would say so.
      follow()
    }
  }

  private func refetchFirstLeg() async {
    followedAt = now()
    let fix = location
    let mine = routeCount
    let selected = mode
    let origin = model.flatMap { OriginPolicy.resolve(explicit: chosenOrigin, location: fix, hotel: $0.hotel, stops: $0.stops) }
    if let first = LiveRoute.legs(origin: origin, stops: stops).first, needsFetch(first.key(selected)) {
      let leg = await cache.leg(from: first.from.coordinate, to: first.to.coordinate, mode: selected)
      // The day, its start or its mode changed: a whole refresh is on its way.
      guard mine == routeCount, selected == mode else { return }
      legs[first.key(selected)] = leg
    }
    // Only now, so the route never goes blank between two fixes.
    routeLocation = fix
    forgetOldLegs()
  }

  /// From the app's network watcher. Back online sends the kept ticks.
  func setOffline(_ offline: Bool) {
    guard offline != isOffline else { return }
    isOffline = offline
    guard !offline else {
      scheduleRetry()
      return
    }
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
    if let mark = unsent[stopID] {
      outbox.remove(mark)
      unsent[stopID] = nil
    }
    queue.remove(stopID: stopID)
    scheduleRoute()
  }

  /// Adds a stop to the day shown, after `afterStopID` or at the end.
  func add(_ stop: Loci_Trip_TripStop, afterStopID: String? = nil) {
    guard canReorder else { return }
    queue.add(stop, dayID: dayID, afterStopID: afterStopID)
    scheduleRoute()
  }

  /// Leaving the screen: a save still waiting goes now, and nothing is tried
  /// again until it is back.
  func leave() async {
    isShowing = false
    for task in [retryTask, followTask, throttleTask] { task?.cancel() }
    (retryTask, followTask, throttleTask) = (nil, nil, nil)
    await queue.flush()
  }

  /// Back in front after the background.
  func resume() async {
    isShowing = true
    await reload()
  }

  /// The day shown is gone from the trip (removed in Overview, or elsewhere):
  /// the one that took its place is shown, else the last. An empty day stays.
  private func keepADay() {
    let days = queue.trip.days.sorted { $0.dayNumber < $1.dayNumber }
    guard !days.contains(where: { $0.id == dayID }) else {
      dayNumber = days.first { $0.id == dayID }?.dayNumber ?? dayNumber
      return
    }
    if let next = days.first(where: { $0.dayNumber >= dayNumber }) ?? days.last { select(dayID: next.id) }
  }

  /// Reads the trip again. Unsaved reorders and unsent ticks stay on top. A
  /// trip that comes back also ends "offline" and sends the kept ticks.
  /// False when the server gave no trip. With `notesOffline`, a read that failed
  /// for want of a network says the phone is offline; one given up on does not.
  @discardableResult
  func reload(notesOffline: Bool = false) async -> Bool {
    let marksBefore = markCount
    let fresh: Trip
    do {
      fresh = try await client.trip(queue.server.id)
    } catch {
      if notesOffline, !error.isCancelled, !Task.isCancelled, StopMarkFailure(error) == .offline { isOffline = true }
      scheduleRetry()
      return false
    }
    // An older copy is refused below, and the noted marks stay.
    if fresh.version >= queue.server.version { queue.holdsNotedHistory = false }
    queue.adopt(fresh)
    // The server answered, so the phone is not offline after all.
    isOffline = false
    // The trip now carries the ticks made here, unless one was answered
    // while it was being read.
    if marksBefore == markCount { confirmed = [:] }
    dropOlderTicks()
    scheduleRoute()
    await flushTicks()
    return true
  }

  // MARK: Walk

  /// A stop's state on any day of the trip, as the day screen would show it:
  /// an unsent tick, then one the server took, then what the trip says.
  func status(ofStop stopID: String) -> LiveStopStatus? {
    if let mark = unsent[stopID] { return mark.status }
    if let status = confirmed[stopID] { return status }
    return queue.trip.days.lazy.flatMap(\.stops).first { $0.id == stopID }.map { LiveStopStatus($0.status) }
  }

  /// A tick from a walk. The walk may be on a day other than the one shown
  /// (the traveller looked ahead), so that day is shown first: a tick is
  /// always made on the day on screen.
  func mark(stopID: String, _ status: LiveStopStatus, onDay walkDayID: String) async {
    if walkDayID != dayID, queue.trip.days.contains(where: { $0.id == walkDayID }) { select(dayID: walkDayID) }
    await mark(stopID: stopID, status)
  }

  // MARK: Ticks

  /// Marks a stop open, done or skipped. The screen changes at once. Offline,
  /// the tick is kept and sent later; refused, it is taken back and said.
  func mark(stopID: String, _ status: LiveStopStatus) async {
    guard canEdit, !ReorderQueue.isBeingAdded(stopID), let stop = stops.first(where: { $0.id == stopID }), stop.status != status
    else { return }
    await tick(stop, dayID: dayID, status)
  }

  /// One visit per stop. When the server filed it with the tick, arrivals
  /// there send no RecordVisit; when it did not (an older server), they send
  /// it as they always have. The tick itself never sends one.
  private func noteVisit(_ mark: StopMark, recorded: Bool) {
    guard let visit = mark.visit else { return }
    if mark.status != .done {
      ledger.reopened(visit, accountID: mark.accountID, now: now())
    } else if recorded {
      ledger.hold(visit, accountID: mark.accountID, on: mark.fix?.observedAt ?? mark.markedAt, now: now())
    }
  }

  /// Where the phone is at this tick, when it has said so lately.
  private func fixNow() -> StopMark.Fix? {
    guard let phone, abs(now().timeIntervalSince(phone.timestamp)) <= Self.freshFix else { return nil }
    return StopMark.Fix(phone)
  }

  private func visit(to stop: LiveStop) -> SpotVisit? {
    guard var place = stop.place else { return nil }
    place.name = stop.name
    if place.city.isEmpty { place.city = stop.cityName }
    return SpotVisit(place, tripID: queue.server.id)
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

  /// What the outbox has for the account and trip. Another screen of the app
  /// may have set a newer choice for a stop, or sent this one's.
  private func readKept() {
    let kept = outbox.marks(accountID: accountID(), tripID: queue.server.id, now: now())
    let fresh = Dictionary(kept.map { ($0.stopID, $0) }) { _, newer in newer }
    if fresh != unsent { unsent = fresh }
  }

  /// A stop ticked on the web or another phone after the tick kept here: the
  /// later choice stands.
  private func dropOlderTicks() {
    for stop in queue.server.days.flatMap(\.stops) where stop.hasStatusAt {
      guard let mark = unsent[stop.id], stop.statusAt.date > mark.markedAt else { continue }
      outbox.remove(mark)
      unsent[stop.id] = nil
    }
  }

  /// The server took the tick.
  private func confirm(_ mark: StopMark, _ response: Loci_Gamification_MarkStopResponse) {
    markCount += 1
    confirmed[mark.stopID] = mark.status
    if unsent[mark.stopID] == mark { unsent[mark.stopID] = nil }
    queue.noteStatus(mark.status, stopID: mark.stopID, at: mark.markedAt)
    lastMark = response
    let day = queue.trip.days.first { $0.id == mark.dayID }
    celebrate(TickAnswer(mark: mark, response: response, dayNumber: day.map { Int($0.dayNumber) }, tripTitle: queue.trip.title))
    noteVisit(mark, recorded: response.visitRecorded)
    onMarked?()
  }

  /// Ticks that could not be sent, and a trip that could not be read, are
  /// tried again while the screen is up, with growing pauses.
  private func scheduleRetry() {
    guard isShowing, isOffline, retryTask == nil else { return }
    let wait = Self.retryPause(after: retryCount)
    retryCount += 1
    retryTask = Task {
      await pause(wait)
      guard !Task.isCancelled else { return }
      retryTask = nil
      if unsent.isEmpty { await reload() } else { await flushTicks() }
    }
  }

  private func send(_ mark: StopMark, name: String) async {
    readKept()
    // A later tick on the same stop took this one's place, or the account changed.
    guard unsent[mark.stopID] == mark else { return }
    do {
      let response = try await marks.mark(mark)
      outbox.remove(mark)
      confirm(mark, response)
      isOffline = false
      retryCount = 0
      await sendKept()
    } catch {
      switch StopMarkFailure(error) {
      case .offline:
        // Already in the outbox; it goes out with the next flush.
        isOffline = true
        scheduleRetry()
      case .refused:
        outbox.remove(mark)
        takeBack(mark, name: name)
      }
    }
  }

  private func sendKept() async {
    readKept()
    guard !unsent.isEmpty else { return }
    let account = accountID()
    let result = await outbox.flush(accountID: account, tripID: queue.server.id, using: marks) { self.accountID() == account }
    for answered in result.sent {
      // A tick made while another was in flight is answered here, not in
      // its own `send`: its points and finished day must not be lost.
      confirm(answered.mark, answered.response)
    }
    for mark in result.refused {
      takeBack(mark, name: stops.first { $0.id == mark.stopID }?.name ?? "")
    }
    isOffline = result.isOffline
    if isOffline { scheduleRetry() } else { retryCount = 0 }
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

  /// Looks at the route again, soon, in every mode. Legs already answered
  /// come from the cache, so a reorder fetches only the legs it changed.
  func scheduleRoute() {
    let plan = plan
    for other in TravelMode.allCases where other != mode { totalsPlan[other] = plan }
    routeTask = Task { await self.refreshRoute() }
  }

  /// Keeps the legs the selected mode draws and the other modes' totals need.
  private func forgetOldLegs() {
    var wanted = Set(plan.map { $0.key(mode) })
    for other in TravelMode.allCases where other != mode {
      wanted.formUnion((totalsPlan[other] ?? plan).map { $0.key(other) })
    }
    legs = legs.filter { wanted.contains($0.key) }
  }

  /// Fetches the legs the route needs: the selected mode first, all its legs
  /// at once; then the other modes for their totals, one mode and one leg at
  /// a time, so the selected mode is never kept waiting behind them.
  func refreshRoute() async {
    routeCount += 1
    let mine = routeCount
    let plan = plan
    let selected = mode
    forgetOldLegs()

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
      for leg in totalsPlan[other] ?? plan where needsFetch(leg.key(other)) {
        guard mine == routeCount else { return }
        let answer = await cache.leg(from: leg.from.coordinate, to: leg.to.coordinate, mode: other)
        guard mine == routeCount else { return }
        legs[leg.key(other)] = answer
      }
    }
    let wait = await cache.throttleWait()
    guard mine == routeCount else { return }
    // Refused for now is not "none here": ask again before judging.
    if let wait { askAgain(after: wait) }
    guard wait == nil, !hasNoCycling, Self.cyclingIsMissing(plan: plan, legs: legs) else { return }
    hasNoCycling = true
    // A day kept on Bike from somewhere that had it.
    if mode == .bike {
      mode = .walk
      scheduleRoute()
    }
  }

  /// The provider said to wait: what is an estimate for now is asked for once
  /// the wait is over.
  private func askAgain(after wait: TimeInterval) {
    guard isShowing, throttleTask == nil, legs.values.contains(where: \.isEstimate) else { return }
    throttleTask = Task {
      await pause(.seconds(wait))
      guard !Task.isCancelled else { return }
      throttleTask = nil
      await refreshRoute()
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

extension LiveDayStore {
  /// The phone's last reading, which a fix may use when it is young enough.
  var lastReading: CLLocation? { phone }
}

// MARK: A tick on any day
extension LiveDayStore {
  /// A tick on a stop of any day of the trip, sent with that day's id. The day shown
  /// stays: a walk over what is left ticks across days without moving the Day tab
  /// (`select(dayID:)` would reset the mode and start and count the day as opened again).
  func markAnywhere(stopID: String, _ status: LiveStopStatus) async {
    guard canEdit, !ReorderQueue.isBeingAdded(stopID), self.status(ofStop: stopID) != status,
      let day = queue.trip.days.first(where: { $0.stops.contains { $0.id == stopID } }),
      let stop = LiveDayModel(trip: queue.trip, dayID: day.id, statuses: shownStatuses)?.stops.first(where: { $0.id == stopID })
    else { return }
    await tick(stop, dayID: day.id, status)
  }

  /// The server marked these stops seen ("Mark them seen"). It answers with no trip,
  /// so this is written here as `confirm` writes a tick, and the rows and Undo do not
  /// wait for a read. A hand tick not answered yet stays as it is.
  func noteSeen(_ stopIDs: [String]) {
    readKept()
    for stopID in stopIDs where unsent[stopID] == nil {
      confirmed[stopID] = nil
      queue.noteStatus(.done, stopID: stopID, at: now(), fromHistory: true)
    }
    scheduleRoute()
  }

  /// The stop has a tick the server has not answered for yet.
  func isUnsent(_ stopID: String) -> Bool { unsent[stopID] != nil }

  /// What each stop shows on top of the trip: a tick the server took, then an unsent one.
  private var shownStatuses: [String: LiveStopStatus] {
    var statuses = confirmed
    for (stopID, mark) in unsent { statuses[stopID] = mark.status }
    return statuses
  }

  /// Sets the stop's state on its day. The screen changes at once; the tick is kept on
  /// the phone and sent in turn.
  private func tick(_ stop: LiveStop, dayID: String, _ status: LiveStopStatus) async {
    let account = accountID()
    // A tick nobody owns could be shown to, or sent by, the next account.
    guard !account.isEmpty else {
      ownNotice = Self.signedOutNotice
      return
    }
    let mark = StopMark(
      accountID: account,
      tripID: queue.server.id,
      dayID: dayID,
      stopID: stop.id,
      status: status,
      markedAt: now(),
      fix: status == .done ? fixNow() : nil,
      visit: visit(to: stop)
    )
    unsent[stop.id] = mark
    // Kept on the phone from the moment it is set, so an app killed before
    // the answer does not lose it.
    outbox.put(mark)
    scheduleRoute()
    await enqueue { await self.send(mark, name: stop.name) }
  }
}

// MARK: Fix my day
extension LiveDayStore {
  /// Before a fix: pending reorder saves land (they move the version the fix is based on), then
  /// kept ticks go out, through `flushTicks`' own account guard.
  func flushForFix() async {
    await queue.flush()
    await flushTicks()
  }

  /// A fix came back. The stops it changed give way: a kept tick on one is dropped and its
  /// confirmed mark cleared, so the trip's status shows. Every other stop's marks stay. A trip
  /// of another id is ignored.
  func adoptFix(_ trip: Loci_Trip_TripDraft, changed: Set<String>) async {
    guard trip.id == queue.server.id else { return }
    for mark in outbox.marks(accountID: accountID(), tripID: trip.id, now: now()) where changed.contains(mark.stopID) {
      outbox.remove(mark)
    }
    for stopID in changed {
      if let mark = unsent[stopID] { outbox.remove(mark) }
      unsent[stopID] = nil
      confirmed[stopID] = nil
    }
    queue.adopt(trip)
    scheduleRoute()
  }
}

extension LiveDayStore {
  /// A trip an edit, a fix or an Undo wrote, handed on by a walk on this trip: it shows here at
  /// once, whether or not the screen is still open. A confirmed mark the newer trip disagrees with
  /// gives way; unsent ticks stay on top, as after `reload`, unless the trip's own status is newer
  /// than the tick. An older copy or another trip is ignored.
  func adoptEdited(_ trip: Trip) {
    guard trip.id == queue.server.id, trip.version >= queue.server.version else { return }
    let statuses = Dictionary(trip.days.flatMap(\.stops).map { ($0.id, LiveStopStatus($0.status)) }) { first, _ in first }
    for (stopID, status) in confirmed where statuses[stopID] != status {
      confirmed[stopID] = nil
    }
    queue.adopt(trip)
    dropOlderTicks()
  }
}

extension FixDayHost {
  /// The live day's host: it reads the store's server trip when asked, so the fix's
  /// base version is the one after `flushForFix`. A walk passes its own day, so its fix goes
  /// there even while the store shows another; nil is the day the store shows.
  init(store: LiveDayStore, dayID: String? = nil) {
    self.init(
      tripID: store.queue.server.id,
      dayID: dayID ?? store.dayID,
      trip: { store.queue.server },
      isOffline: { store.isOffline },
      recentReading: { store.lastReading },
      flush: { await store.flushForFix() },
      adopt: { next, changed in await store.adoptFix(next, changed: changed) }
    )
  }
}
