import Connect
import Foundation
import LociConnectProto
import Observation
import SwiftProtobuf

/// Putting a wanted order back on a day that changed elsewhere.
nonisolated enum ReorderReplay {
  /// Stops still in the day take the wanted order. Stops the wanted order
  /// does not know (added elsewhere) keep their place after the stop they
  /// follow on the server. Stops that are gone are dropped.
  static func merge(wanted: [String], server: [String]) -> [String] {
    let onServer = Set(server)
    let known = Set(wanted)
    var result = wanted.filter(onServer.contains)
    for (index, id) in server.enumerated() where !known.contains(id) {
      // Its predecessor is already placed: a wanted stop, or a newcomer met earlier.
      let after = index > 0 ? result.firstIndex(of: server[index - 1]) : nil
      result.insert(id, at: after.map { $0 + 1 } ?? 0)
    }
    return result
  }
}

/// The traveller's reorders on their way to the server (web:
/// lib/liveday/reorder-queue.ts).
///
/// A drop changes `trip` at once. Saves are queued: one ReorderStops about
/// 600 ms after the last drop, never two in flight, and drops made during a
/// save go into the next one. Each save carries the version of the latest
/// trip the server returned. Moving a stop to another day is MoveStop and
/// waits its turn in the same queue.
///
/// Two copies are kept apart: `server`, the last trip the server returned,
/// and the edits not yet answered for. `trip` is the first with the second
/// applied, so a server answer that lands while there are unsaved drops
/// replaces only what it knows about and the list does not jump back.
@Observable @MainActor final class ReorderQueue {
  typealias Trip = Loci_Trip_TripDraft

  /// One thing the traveller did, as they did it.
  nonisolated enum Edit: Equatable, Sendable {
    /// A stop let go at `toIndex` of its own day, counted with it lifted out.
    case drop(dayID: String, stopID: String, toIndex: Int)
    /// A stop taken to another day. `toIndex` is MoveStop's: the index once
    /// the stop has been taken out.
    case move(stopID: String, toDayID: String, toIndex: Int)
    case remove(stopID: String)
    /// A new stop, after `afterStopID` or at the end of the day. Until the
    /// server answers it is shown under the id it carries here.
    case add(dayID: String, stop: Loci_Trip_TripStop, afterStopID: String?)
    /// A whole order for the day at once: a suggested order the traveller took.
    case order(dayID: String, wanted: [String])
    /// A stop locked in its place, or let go.
    case lock(stopID: String, locked: Bool)
  }

  /// One request to the server.
  nonisolated enum Save: Equatable, Sendable {
    case reorder(dayID: String, wanted: [String])
    case move(stopID: String, toDayID: String, toIndex: Int)
    case remove(stopID: String)
    case add(dayID: String, stop: Loci_Trip_TripStop, afterStopID: String?)
    case lock(stopID: String, locked: Bool)
  }

  /// What a stop added here is called until the server names it. A row with
  /// such an id is on its way: it cannot be dragged or ticked yet.
  nonisolated static let addedPrefix = "adding-"

  nonisolated static func isBeingAdded(_ stopID: String) -> Bool { stopID.hasPrefix(addedPrefix) }

  static let debounce = Duration.milliseconds(600)
  static let conflictNotice = String(localized: "This trip changed somewhere else. Showing the latest order.")
  static let failedNotice = String(localized: "Couldn't save the new order. Showing the last saved one.")
  static let removeFailedNotice = String(localized: "Couldn't remove that stop. It is back in the day.")
  static let addFailedNotice = String(localized: "Couldn't add that stop. Try again.")
  static let lockFailedNotice = String(localized: "Couldn't change that stop's lock. It is back as it was.")

  /// The last trip the server returned.
  private(set) var server: Trip
  /// Edits waiting for a save.
  private(set) var pending: [Edit] = []
  /// The save in flight.
  private(set) var saving: Save?
  /// The server copy holds marks written here for "Mark them seen", and the trip
  /// has not been read since. It is not the server's word, so nothing is healed from it.
  var holdsNotedHistory = false
  /// Shown once after a save that did not stick.
  var notice: String?
  /// Called when the server's copy changed or a save gave up, so whoever
  /// draws the route can look again.
  @ObservationIgnored var onSettled: (() -> Void)?
  /// Called with the old and the new trip when a newer server copy is taken.
  @ObservationIgnored var onServerTrip: ((_ old: Trip, _ new: Trip) -> Void)?
  /// Called when the server does not know a call the queue made (a lock on
  /// a server that predates them), so the screen can stop offering it.
  @ObservationIgnored var onUnimplemented: (() -> Void)?

  @ObservationIgnored private let client: TripEditClient
  @ObservationIgnored private let delay: @Sendable (Duration) async -> Void
  @ObservationIgnored private var timer: Task<Void, Never>?
  @ObservationIgnored private var timerCount = 0
  @ObservationIgnored private var drain: Task<Void, Never>?
  /// The wait after the last drop is over: what is pending may go.
  @ObservationIgnored private var isDue = false
  @ObservationIgnored private var isFlushing = false
  @ObservationIgnored private var addCount = 0

  init(
    trip: Trip,
    client: TripEditClient = .live,
    delay: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }
  ) {
    server = trip
    self.client = client
    self.delay = delay
  }

  /// The trip as the screen shows it: the server's, with every edit the
  /// server has not answered for applied on top.
  var trip: Trip {
    var shown = server
    if let saving { shown = Self.applying(saving, to: shown) }
    return pending.reduce(shown) { Self.applying($1, to: $0) }
  }

  /// Only the owner reorders; everyone else reads the same route.
  var canEdit: Bool { !server.hasOwner }

  var hasUnsaved: Bool { saving != nil || !pending.isEmpty }

  // MARK: Edits

  /// A stop let go at `toIndex` of `dayID`'s list, counted with the stop
  /// lifted out. Shown at once, saved after the wait.
  func drop(stopID: String, toIndex: Int, dayID: String) {
    guard canEdit, !Self.isBeingAdded(stopID), let order = TripOrder.stopIDs(dayID: dayID, in: trip) else { return }
    guard TripOrder.dropping(stopID, at: toIndex, in: order) != order else { return }
    pending.append(.drop(dayID: dayID, stopID: stopID, toIndex: toIndex))
    schedule()
  }

  /// A stop taken to another day. Goes out in turn, after the reorders made
  /// before it.
  func move(stopID: String, toDayID: String, toIndex: Int) {
    let shown = trip
    guard canEdit, !Self.isBeingAdded(stopID), let from = TripOrder.dayID(ofStop: stopID, in: shown), from != toDayID,
      shown.days.contains(where: { $0.id == toDayID })
    else { return }
    pending.append(.move(stopID: stopID, toDayID: toDayID, toIndex: toIndex))
    schedule()
  }

  /// Takes a stop off the trip. Shown at once; sent in turn, after the
  /// reorders made before it, so it cannot race them.
  func remove(stopID: String) {
    guard canEdit, !Self.isBeingAdded(stopID), TripOrder.dayID(ofStop: stopID, in: trip) != nil else { return }
    pending.append(.remove(stopID: stopID))
    sendSoon()
  }

  /// Adds a stop to a day, after `afterStopID` or at its end. Shown at once
  /// under a name of its own; the server's answer replaces it.
  func add(_ stop: Loci_Trip_TripStop, dayID: String, afterStopID: String? = nil) {
    guard canEdit, trip.days.contains(where: { $0.id == dayID }) else { return }
    var stop = stop
    addCount += 1
    stop.id = "\(Self.addedPrefix)\(addCount)"
    pending.append(.add(dayID: dayID, stop: stop, afterStopID: afterStopID))
    sendSoon()
  }

  /// A whole new order for a day, as one save: a suggested order taken. Drops
  /// made after it, within the wait, go out in the same save. Ignored unless
  /// it holds exactly the day's stops.
  func reorder(dayID: String, wanted: [String]) {
    guard canEdit, !wanted.contains(where: Self.isBeingAdded), let current = TripOrder.stopIDs(dayID: dayID, in: trip),
      wanted != current, wanted.count == current.count, Set(wanted) == Set(current)
    else { return }
    pending.append(.order(dayID: dayID, wanted: wanted))
    schedule()
  }

  /// Locks a stop in its place, or lets it go. Shown at once; sent in turn,
  /// after the edits made before it, with the version they leave.
  func lock(stopID: String, locked: Bool) {
    guard canEdit, !Self.isBeingAdded(stopID), let now = TripOrder.isLocked(stopID, in: trip), now != locked else { return }
    pending.append(.lock(stopID: stopID, locked: locked))
    sendSoon()
  }

  /// Sends what is pending now, without the wait, and returns when the queue
  /// is empty. For leaving the screen.
  func flush() async {
    timerCount += 1
    timer?.cancel()
    timer = nil
    isFlushing = true
    startDrain()
    await drain?.value
    isFlushing = false
  }

  /// A trip read from the server by someone else (a reload). Edits not yet
  /// answered for stay on top of it.
  func adopt(_ trip: Trip) {
    guard trip.id == server.id else { return }
    accept(trip)
    onSettled?()
  }

  /// A tick the server took. It answers with no trip, so the copy in hand is
  /// told here; what is drawn from that copy offline then shows it. A real tick,
  /// whatever its status, is no longer one seen before the trip; only "Mark them
  /// seen" notes one that is (`fromHistory`).
  func noteStatus(_ status: LiveStopStatus, stopID: String, at date: Date, fromHistory: Bool = false) {
    guard let day = server.days.firstIndex(where: { $0.stops.contains { $0.id == stopID } }),
      let index = server.days[day].stops.firstIndex(where: { $0.id == stopID })
    else { return }
    var next = server
    next.days[day].stops[index].status = status.proto
    next.days[day].stops[index].fromHistory = fromHistory
    if fromHistory { holdsNotedHistory = true }
    if status == .open {
      next.days[day].stops[index].clearStatusAt()
    } else {
      next.days[day].stops[index].statusAt = .init(date: date)
    }
    let old = server
    server = next
    onServerTrip?(old, next)
  }

  // MARK: Sending

  private func schedule() {
    isDue = false
    timerCount += 1
    let mine = timerCount
    timer?.cancel()
    timer = Task { [delay] in
      await delay(Self.debounce)
      // A later drop or a flush took this wait's place.
      guard mine == self.timerCount else { return }
      self.timer = nil
      self.isDue = true
      self.startDrain()
    }
  }

  /// For an edit with nothing to merge: what is pending goes now, in order.
  private func sendSoon() {
    timerCount += 1
    timer?.cancel()
    timer = nil
    isDue = true
    startDrain()
  }

  private func startDrain() {
    guard drain == nil, !pending.isEmpty else { return }
    drain = Task { await self.runDrain() }
  }

  /// One save at a time, until nothing that is due is left. Drops made during
  /// a save restart the wait and go out when it ends, unless a flush is on.
  private func runDrain() async {
    while isDue || isFlushing, let save = nextSave() {
      await send(save)
    }
    drain = nil
  }

  /// Takes the next request off the queue: one move, or every drop on the
  /// same day up to the next move as a single order.
  private func nextSave() -> Save? {
    while let first = pending.first {
      switch first {
      case let .move(stopID, toDayID, toIndex):
        pending.removeFirst()
        return .move(stopID: stopID, toDayID: toDayID, toIndex: toIndex)
      case .remove(let stopID):
        pending.removeFirst()
        return .remove(stopID: stopID)
      case let .add(dayID, stop, afterStopID):
        pending.removeFirst()
        return .add(dayID: dayID, stop: stop, afterStopID: afterStopID)
      case let .lock(stopID, locked):
        pending.removeFirst()
        return .lock(stopID: stopID, locked: locked)
      case .drop(let dayID, _, _), .order(let dayID, _):
        let current = TripOrder.stopIDs(dayID: dayID, in: server)
        var wanted = current ?? []
        var taken = 0
        // Drops and whole orders on the same day, up to anything else, are one order.
        loop: for edit in pending {
          switch edit {
          case let .drop(otherDay, stopID, toIndex) where otherDay == dayID:
            wanted = TripOrder.dropping(stopID, at: toIndex, in: wanted)
          case let .order(otherDay, order) where otherDay == dayID:
            wanted = ReorderReplay.merge(wanted: order, server: wanted)
          default:
            break loop
          }
          taken += 1
        }
        pending.removeFirst(taken)
        // The day is gone, or the drops cancel out: nothing to send.
        if let current, wanted != current { return .reorder(dayID: dayID, wanted: wanted) }
      }
    }
    return nil
  }

  private func send(_ save: Save) async {
    saving = save
    defer {
      saving = nil
      onSettled?()
    }
    do {
      accept(try await perform(save))
    } catch {
      if error.isVersionConflict || Self.isGone(save, error) {
        await replay(save)
      } else if error.isUnimplemented, case .lock = save {
        notice = Self.lockFailedNotice
        onUnimplemented?()
      } else if !error.isCancelled {
        // `saving` clears, so the screen is back on the server's order, with
        // any later drop still on top and tried on its own.
        notice = Self.failedNotice(for: save)
      }
    }
  }

  /// After a conflict: refetch, re-apply the wanted order once, save once
  /// more. If that fails too the server's order stands and the traveller is told.
  private func replay(_ save: Save) async {
    do {
      accept(try await client.trip(server.id))
    } catch {
      if !error.isCancelled { notice = Self.failedNotice(for: save) }
      return
    }
    switch Self.replayed(save, on: server) {
    case .alreadyThere:
      return
    case .impossible:
      notice = Self.conflictNotice
    case .send(let retry):
      saving = retry
      do {
        accept(try await perform(retry))
      } catch {
        if !error.isCancelled { notice = Self.conflictNotice }
      }
    }
  }

  /// The server has no such stop to remove: look at the trip again, where its
  /// being gone is what was wanted.
  private static func isGone(_ save: Save, _ error: TripRPCError) -> Bool {
    switch save {
    case .remove, .lock: error.code == .invalidArgument || error.code == .notFound
    case .reorder, .move, .add: false
    }
  }

  private func perform(_ save: Save) async throws(TripRPCError) -> Trip {
    switch save {
    case let .reorder(dayID, wanted):
      try await client.reorder(server.id, dayID, wanted, server.version)
    case let .move(stopID, toDayID, toIndex):
      try await client.move(server.id, stopID, toDayID, toIndex, server.version)
    case .remove(let stopID):
      try await client.remove(server.id, stopID, server.version)
    case let .add(dayID, stop, afterStopID):
      try await client.add(server.id, dayID, Self.unnamed(stop), afterStopID, server.version)
    case let .lock(stopID, locked):
      try await client.lock(server.id, stopID, locked, server.version)
    }
  }

  private static func failedNotice(for save: Save) -> String {
    switch save {
    case .reorder, .move: failedNotice
    case .remove: removeFailedNotice
    case .add: addFailedNotice
    case .lock: lockFailedNotice
    }
  }

  /// The stop as the server is sent it: without the id it was shown under.
  nonisolated private static func unnamed(_ stop: Loci_Trip_TripStop) -> Loci_Trip_TripStop {
    var stop = stop
    stop.id = ""
    return stop
  }

  private func accept(_ next: Trip) {
    // A newer trip may have arrived while this answer was on its way (a
    // reload during a save): the higher version stays.
    guard next.version >= server.version else { return }
    var next = next
    // Edit responses carry the trip but not who is looking at it.
    if next.viewerRole == .unspecified { next.viewerRole = server.viewerRole }
    guard next != server else { return }
    let old = server
    server = next
    onServerTrip?(old, next)
  }

  // MARK: Pure

  nonisolated enum Replay: Equatable, Sendable {
    case send(Save)
    /// The trip is already as wanted.
    case alreadyThere
    /// What the save was about is gone.
    case impossible
  }

  /// What to send for `save` against a trip that changed elsewhere.
  nonisolated static func replayed(_ save: Save, on trip: Trip) -> Replay {
    switch save {
    case let .reorder(dayID, wanted):
      guard let current = TripOrder.stopIDs(dayID: dayID, in: trip) else { return .impossible }
      let merged = ReorderReplay.merge(wanted: wanted, server: current)
      return merged == current ? .alreadyThere : .send(.reorder(dayID: dayID, wanted: merged))
    case let .move(stopID, toDayID, toIndex):
      guard let from = TripOrder.dayID(ofStop: stopID, in: trip), let target = TripOrder.stopIDs(dayID: toDayID, in: trip) else {
        return .impossible
      }
      if from == toDayID { return .alreadyThere }
      return .send(.move(stopID: stopID, toDayID: toDayID, toIndex: min(max(toIndex, 0), target.count)))
    case .remove(let stopID):
      // Someone else took it off already.
      return TripOrder.dayID(ofStop: stopID, in: trip) == nil ? .alreadyThere : .send(save)
    case let .add(dayID, stop, afterStopID):
      guard let current = TripOrder.stopIDs(dayID: dayID, in: trip) else { return .impossible }
      // The stop it was to follow is gone: the end of the day will do.
      let after = afterStopID.flatMap { current.contains($0) ? $0 : nil }
      return .send(.add(dayID: dayID, stop: stop, afterStopID: after))
    case let .lock(stopID, locked):
      // A stop taken off elsewhere has nothing left to lock.
      guard let now = TripOrder.isLocked(stopID, in: trip) else { return .alreadyThere }
      return now == locked ? .alreadyThere : .send(save)
    }
  }

  nonisolated static func applying(_ save: Save, to trip: Trip) -> Trip {
    switch save {
    case let .reorder(dayID, wanted):
      guard let current = TripOrder.stopIDs(dayID: dayID, in: trip) else { return trip }
      return TripOrder.applying(order: ReorderReplay.merge(wanted: wanted, server: current), dayID: dayID, to: trip)
    case let .move(stopID, toDayID, toIndex):
      return TripOrder.applyingMove(stopID: stopID, toDayID: toDayID, toIndex: toIndex, to: trip)
    case .remove(let stopID):
      return TripOrder.removing(stopID, from: trip)
    case let .add(dayID, stop, afterStopID):
      return TripOrder.adding(stop, dayID: dayID, afterStopID: afterStopID, to: trip)
    case let .lock(stopID, locked):
      return TripOrder.settingLocked(locked, stopID: stopID, in: trip)
    }
  }

  nonisolated static func applying(_ edit: Edit, to trip: Trip) -> Trip {
    switch edit {
    case let .drop(dayID, stopID, toIndex):
      guard let current = TripOrder.stopIDs(dayID: dayID, in: trip) else { return trip }
      return TripOrder.applying(order: TripOrder.dropping(stopID, at: toIndex, in: current), dayID: dayID, to: trip)
    case let .move(stopID, toDayID, toIndex):
      return TripOrder.applyingMove(stopID: stopID, toDayID: toDayID, toIndex: toIndex, to: trip)
    case .remove(let stopID):
      return TripOrder.removing(stopID, from: trip)
    case let .add(dayID, stop, afterStopID):
      return TripOrder.adding(stop, dayID: dayID, afterStopID: afterStopID, to: trip)
    case let .order(dayID, wanted):
      guard let current = TripOrder.stopIDs(dayID: dayID, in: trip) else { return trip }
      return TripOrder.applying(order: ReorderReplay.merge(wanted: wanted, server: current), dayID: dayID, to: trip)
    case let .lock(stopID, locked):
      return TripOrder.settingLocked(locked, stopID: stopID, in: trip)
    }
  }
}
