import Foundation
import LociConnectProto
import Observation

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
  }

  /// One request to the server.
  nonisolated enum Save: Equatable, Sendable {
    case reorder(dayID: String, wanted: [String])
    case move(stopID: String, toDayID: String, toIndex: Int)
  }

  static let debounce = Duration.milliseconds(600)
  static let conflictNotice = String(localized: "This trip changed somewhere else. Showing the latest order.")
  static let failedNotice = String(localized: "Couldn't save the new order. Showing the last saved one.")

  /// The last trip the server returned.
  private(set) var server: Trip
  /// Edits waiting for a save.
  private(set) var pending: [Edit] = []
  /// The save in flight.
  private(set) var saving: Save?
  /// Shown once after a save that did not stick.
  var notice: String?
  /// Called when the server's copy changed or a save gave up, so whoever
  /// draws the route can look again.
  @ObservationIgnored var onSettled: (() -> Void)?

  @ObservationIgnored private let client: TripEditClient
  @ObservationIgnored private let delay: @Sendable (Duration) async -> Void
  @ObservationIgnored private var timer: Task<Void, Never>?
  @ObservationIgnored private var timerCount = 0
  @ObservationIgnored private var drain: Task<Void, Never>?
  /// The wait after the last drop is over: what is pending may go.
  @ObservationIgnored private var isDue = false
  @ObservationIgnored private var isFlushing = false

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
    guard canEdit, let order = TripOrder.stopIDs(dayID: dayID, in: trip) else { return }
    guard TripOrder.dropping(stopID, at: toIndex, in: order) != order else { return }
    pending.append(.drop(dayID: dayID, stopID: stopID, toIndex: toIndex))
    schedule()
  }

  /// A stop taken to another day. Goes out in turn, after the reorders made
  /// before it.
  func move(stopID: String, toDayID: String, toIndex: Int) {
    let shown = trip
    guard canEdit, let from = TripOrder.dayID(ofStop: stopID, in: shown), from != toDayID,
      shown.days.contains(where: { $0.id == toDayID })
    else { return }
    pending.append(.move(stopID: stopID, toDayID: toDayID, toIndex: toIndex))
    schedule()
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
      case .drop(let dayID, _, _):
        let current = TripOrder.stopIDs(dayID: dayID, in: server)
        var wanted = current ?? []
        var taken = 0
        for edit in pending {
          guard case let .drop(otherDay, stopID, toIndex) = edit, otherDay == dayID else { break }
          wanted = TripOrder.dropping(stopID, at: toIndex, in: wanted)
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
      if error.isVersionConflict {
        await replay(save)
      } else if !error.isCancelled {
        // `saving` clears, so the screen is back on the server's order, with
        // any later drop still on top and tried on its own.
        notice = Self.failedNotice
      }
    }
  }

  /// After a conflict: refetch, re-apply the wanted order once, save once
  /// more. If that fails too the server's order stands and the traveller is told.
  private func replay(_ save: Save) async {
    do {
      accept(try await client.trip(server.id))
    } catch {
      if !error.isCancelled { notice = Self.failedNotice }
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

  private func perform(_ save: Save) async throws(TripRPCError) -> Trip {
    switch save {
    case let .reorder(dayID, wanted):
      try await client.reorder(server.id, dayID, wanted, server.version)
    case let .move(stopID, toDayID, toIndex):
      try await client.move(server.id, stopID, toDayID, toIndex, server.version)
    }
  }

  private func accept(_ next: Trip) {
    // A newer trip may have arrived while this answer was on its way (a
    // reload during a save): the higher version stays.
    guard next.version >= server.version else { return }
    var next = next
    // Edit responses carry the trip but not who is looking at it.
    if next.viewerRole == .unspecified { next.viewerRole = server.viewerRole }
    server = next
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
    }
  }

  nonisolated static func applying(_ save: Save, to trip: Trip) -> Trip {
    switch save {
    case let .reorder(dayID, wanted):
      guard let current = TripOrder.stopIDs(dayID: dayID, in: trip) else { return trip }
      return TripOrder.applying(order: ReorderReplay.merge(wanted: wanted, server: current), dayID: dayID, to: trip)
    case let .move(stopID, toDayID, toIndex):
      return TripOrder.applyingMove(stopID: stopID, toDayID: toDayID, toIndex: toIndex, to: trip)
    }
  }

  nonisolated static func applying(_ edit: Edit, to trip: Trip) -> Trip {
    switch edit {
    case let .drop(dayID, stopID, toIndex):
      guard let current = TripOrder.stopIDs(dayID: dayID, in: trip) else { return trip }
      return TripOrder.applying(order: TripOrder.dropping(stopID, at: toIndex, in: current), dayID: dayID, to: trip)
    case let .move(stopID, toDayID, toIndex):
      return TripOrder.applyingMove(stopID: stopID, toDayID: toDayID, toIndex: toIndex, to: trip)
    }
  }
}
