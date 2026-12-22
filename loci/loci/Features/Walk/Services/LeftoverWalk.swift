import Connect
import CoreLocation
import Foundation
import LociConnectProto
import Observation

/// "Pick up where you left off": one city's open and skipped stops as a walk.
///
/// `open` picks the city, orders the stops once and hands over a `WalkDay`; the
/// Walk itself (`StopWalk`) runs on it with `ticks`. A stop skipped earlier is
/// offered again on this walk only: the trip still has it skipped, and "Not now"
/// puts it away again without telling the server what it already says.
@MainActor @Observable final class LeftoverWalk {
  enum Phase: Equatable { case ordering, ready(WalkDay), nothingLeft }

  /// How long opening may wait, for the phone's position and the server's order together.
  static let orderWait: Duration = .seconds(3)

  private(set) var phase = Phase.ordering
  private(set) var cityKey: String?
  private(set) var cityName = ""
  /// Every leftover of the city as the walk opened, placed or not, in walking order.
  private(set) var stopIDs: [String] = []
  /// The fix the walk opened with, for `WalkDayView` to start from. Nil when none came in time.
  private(set) var startFix: CLLocationCoordinate2D?

  /// The city's stops that were skipped when the walk opened.
  private var comeBack: Set<String> = []
  /// Those of them put away again with "Not now".
  private var notNow: Set<String> = []

  @ObservationIgnored private let store: LiveDayStore
  @ObservationIgnored private let fix: @Sendable () async -> CLLocationCoordinate2D?
  @ObservationIgnored private let accountID: () -> String
  @ObservationIgnored private let pause: @Sendable (Duration) async -> Void
  /// Bumped by every `open`: one that has been superseded changes nothing.
  @ObservationIgnored private var opening = 0

  init(
    store: LiveDayStore,
    fix: @escaping @Sendable () async -> CLLocationCoordinate2D?,
    accountID: @escaping () -> String = { AuthSessionManager.shared.currentUserID ?? "" },
    pause: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }
  ) {
    self.store = store
    self.fix = fix
    self.accountID = accountID
    self.pause = pause
  }

  /// Opens the walk on the city asked for, else the one the phone is in, else the
  /// trip's first with stops left. The order is decided here, once. `refresh` reads the trip
  /// again first, inside the same wait, for a screen whose own read was cut off.
  func open(city asked: String? = nil, refresh: (() async -> Void)? = nil) async {
    opening += 1
    let mine = opening
    reset()
    let deadline = Task { [pause] in await pause(Self.orderWait) }
    defer { deadline.cancel() }
    var locating: Task<CLLocationCoordinate2D?, Never>?
    if let refresh {
      // Asked for beside the read, which may use up the wait.
      locating = Task { [fix] in await fix() }
      _ = await Self.first(before: deadline) {
        await refresh()
        return true
      }
      guard mine == opening else { return }
    }
    let left = Leftovers.stops(in: store.trip, statusOf: store.status(ofStop:))
    guard !left.isEmpty else {
      phase = .nothingLeft
      return
    }

    // A position already in hand counts, even with the wait used up.
    let here = await Self.first(before: deadline) { [fix, locating] in
      if let locating { await locating.value } else { await fix() }
    }
    guard mine == opening, let city = Leftovers.chooseCity(left, asked: asked, fix: here) else { return }
    startFix = here
    cityKey = city
    cityName = left.first { $0.cityKey == city }?.cityName ?? ""
    comeBack = Leftovers.comeBackIDs(left, cityKey: city)
    let plan = Leftovers.orderPlan(left, cityKey: city, origin: here)

    let answer = await suggestedOrder(plan, hasFix: here != nil, before: deadline)
    guard mine == opening else { return }
    stopIDs = Leftovers.order(plan, answer: answer)
    phase = .ready(WalkDay.leftovers(trip: store.trip, city: city, order: stopIDs))
  }

  private func reset() {
    phase = .ordering
    cityKey = nil
    cityName = ""
    stopIDs = []
    startFix = nil
    comeBack = []
    notNow = []
  }

  /// The server's order, or nil to keep the trip's: nothing to order, offline, an old
  /// server, no position to order from, a failed call, or no answer by the deadline.
  private func suggestedOrder(_ plan: LeftoverOrderPlan, hasFix: Bool, before deadline: Task<Void, Never>) async -> [String]? {
    let (orders, capability) = (store.orders, store.capability)
    guard let request = plan.request, hasFix, !store.isOffline, capability.support != .old else { return nil }
    return await Self.first(before: deadline) {
      if capability.support == .unknown { await capability.refresh(using: orders) }
      guard !Task.isCancelled, capability.support == .new else { return nil }
      do throws(TripRPCError) {
        return try await orders.suggest(request).orderedIds
      } catch {
        if error.code == .unimplemented { capability.noteUnimplemented() }
        return nil
      }
    }
  }

  /// What `work` answers, or nil once the deadline passes. Whichever ends first decides,
  /// and the other is left behind: a task group would wait for work that ignores its
  /// cancellation, which is the wait this is here to cut short.
  private static func first<T: Sendable>(before deadline: Task<Void, Never>, _ work: @escaping () async -> T?) async -> T? {
    await withCheckedContinuation { continuation in
      let answer = FirstAnswer(continuation)
      let working = Task { answer.give(await work()) }
      Task {
        await deadline.value
        answer.give(nil)
        working.cancel()
      }
    }
  }
}

/// Resumes its continuation with the first answer given and drops the rest.
private final class FirstAnswer<T: Sendable> {
  private var continuation: CheckedContinuation<T?, Never>?

  init(_ continuation: CheckedContinuation<T?, Never>) { self.continuation = continuation }

  func give(_ answer: T?) {
    continuation?.resume(returning: answer)
    continuation = nil
  }
}

// MARK: - The Walk that runs on it

extension LeftoverWalk {
  /// Whether `walk` is under way on what is left of this trip.
  static func isRunning(on walk: StopWalk, tripID: String) -> Bool {
    (walk.phase == .walking || walk.phase == .arrived) && isLeftovers(walk, tripID: tripID)
  }

  private static func isLeftovers(_ walk: StopWalk, tripID: String) -> Bool {
    walk.day?.tripID == tripID && walk.day?.leftCityKey != nil
  }

  /// The session of the leftovers walk under way on this same trip screen's store: Pick up goes
  /// back to it, with its order and what was put away. Nil for one that is over, one in another
  /// city than the one asked for, or one started from a trip screen that is gone, unless
  /// `returnsOnly`: then no new walk may take its place.
  static func underWay(on walk: StopWalk, store: LiveDayStore, city asked: String?, returnsOnly: Bool = false) -> LeftoverWalk? {
    guard isRunning(on: walk, tripID: store.trip.id), let running = walk.ticks?.leftovers, returnsOnly || running.store === store,
      case .ready(let day) = running.phase, day.id == walk.day?.id, asked == nil || asked == running.cityKey
    else { return nil }
    return running
  }

  /// Opens a city for the walk screen. The trip's leftovers walk still running is ended first: this
  /// opening forgets which stops came back, and that walk would see them turn skipped. With no
  /// city asked for, it is the one that walk was in.
  func show(city asked: String?, on walk: StopWalk, refresh: (() async -> Void)? = nil) async {
    let city = asked ?? (Self.isRunning(on: walk, tripID: store.trip.id) ? walk.day?.leftCityKey : nil)
    phase = .ordering
    await endLeftovers(on: walk)
    await open(city: city, refresh: refresh)
    // With no walk to show there is no End either: nothing may be left running.
    if phase == .nothingLeft || isUnwalkable { await endLeftovers(on: walk) }
  }

  /// Gone back to from a trip screen with a store of its own: what was ticked there since.
  func catchUp(with shown: LiveDayStore) async {
    if store !== shown { await store.reload() }
  }

  private func endLeftovers(on walk: StopWalk) async {
    if Self.isLeftovers(walk, tripID: store.trip.id) { await walk.end() }
  }
}

// MARK: - What the screen reads

extension LeftoverWalk {
  /// Ready, but no leftover of the city has a position: there is nothing to walk to.
  var isUnwalkable: Bool {
    guard case .ready(let day) = phase else { return false }
    return day.stops.isEmpty
  }

  /// The cities with stops left, as shown, so the counts fall as stops are seen.
  var cities: [LeftoverCity] {
    Leftovers.cities(Leftovers.stops(in: store.trip, statusOf: status))
  }

  /// The walk's stops still open, as shown.
  var leftCount: Int { stopIDs.count { status($0) == .open } }

  /// A stop as this walk shows it; nil once the trip no longer has it.
  func status(_ stopID: String) -> LiveStopStatus? {
    // Asked of the trip first: the store still answers for a lost stop with a tick kept.
    guard TripProgress.dayID(ofStop: stopID, in: store.trip) != nil, let status = store.status(ofStop: stopID) else { return nil }
    return Leftovers.shown(status, isComeBack: comeBack.contains(stopID), isNotNow: notNow.contains(stopID))
  }

  /// Skipped when the walk opened, and still shown open.
  func isComeBack(_ stopID: String) -> Bool { comeBack.contains(stopID) && status(stopID) == .open }

  /// How the city's walk closes; nil until it is over.
  func end(walkIsOver: Bool) -> LeftoverEnd? {
    Leftovers.end(
      cityName: cityName,
      statuses: stopIDs.compactMap(status),
      others: cities.filter { $0.key != cityKey },
      walkIsOver: walkIsOver
    )
  }
}

// MARK: - Ticks

extension LeftoverWalk {
  /// What `StopWalk` reads and ticks through. Nil until the walk is ready, and for a
  /// reader who may not tick. It keeps this walk alive after its screen has gone.
  var ticks: WalkTicks? {
    let account = accountID()
    guard case .ready = phase, let cityKey, store.canEdit, !account.isEmpty else { return nil }
    var ticks = WalkTicks(store: store, dayID: Leftovers.dayID(cityKey), accountID: account)
    ticks.status = { self.status($0) }
    ticks.mark = { await self.mark($0, $1) }
    ticks.fixHost = nil
    ticks.dayOf = { [store] in TripProgress.dayID(ofStop: $0, in: store.trip) }
    ticks.leftovers = self
    return ticks
  }

  /// "Not now" on a stop that came back, and wanting it after all, are this walk's own
  /// while the server has the stop skipped. A tick for it still unsent says otherwise, so
  /// then, as for every other stop, the change is sent.
  private func mark(_ stopID: String, _ status: LiveStopStatus) async {
    if comeBack.contains(stopID) {
      if status == .skipped { notNow.insert(stopID) } else { notNow.remove(stopID) }
      if status != .done, store.status(ofStop: stopID) == .skipped, !store.isUnsent(stopID) { return }
    }
    await store.markAnywhere(stopID: stopID, status)
  }
}
