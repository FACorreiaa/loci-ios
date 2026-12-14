import CoreLocation
import Foundation
import LociConnectProto
import Observation

/// Who taps a fix chip: the owner fixes the day, a co-planner suggests a fix.
nonisolated enum FixDayRole: Equatable, Sendable {
  case owner, coPlanner

  /// The analytics name, as web sends it.
  var name: String {
    switch self {
    case .owner: "owner"
    case .coPlanner: "co_planner"
    }
  }
}

/// The one "today" decision for the chips. Hosts call it and add no checks of their own.
nonisolated enum FixDayGate {
  /// Nil hides the chips: switch off, a travel day, a day not today in the phone's calendar, or a viewer.
  /// The day is read from `trip` by its id, so a host's stale copy of it decides nothing.
  static func role(
    trip: Loci_Trip_TripDraft,
    day: Loci_Trip_TripDay,
    switchOn: Bool,
    now: Date = Date(),
    calendar: Calendar = .current
  ) -> FixDayRole? {
    guard switchOn, let role = role(of: trip) else { return nil }
    guard let current = trip.days.first(where: { $0.id == day.id }), !current.travelDay,
      let midnight = DayTimeline.localMidnight(of: current, calendar: calendar),
      calendar.isDate(midnight, inSameDayAs: now)
    else { return nil }
    return role
  }

  /// Today's OPEN (or unspecified) stops in order; the first is the closed picker's preselection.
  static func openStops(_ day: Loci_Trip_TripDay) -> [Loci_Trip_TripStop] {
    day.stops.filter { $0.status == .open || $0.status == .unspecified }.sorted { $0.orderIndex < $1.orderIndex }
  }

  /// The editor's owner test (no owner set) with web's role rule: a write's
  /// response may leave the role unspecified on the traveller's own trip, but a
  /// trip someone else owns is never taken for theirs.
  private static func role(of trip: Loci_Trip_TripDraft) -> FixDayRole? {
    switch trip.viewerRole {
    case .coPlanner: .coPlanner
    case .owner, .unspecified: trip.hasOwner ? nil : .owner
    default: nil
    }
  }
}

/// A fix chosen by a link: the chip, and for "closed" the stop.
nonisolated struct FixPreselect: Equatable, Sendable {
  let reason: Loci_Trip_FixReason
  let stopID: String?
}

/// The screen the chips sit on.
struct FixDayHost {
  var tripID: String
  var dayID: String
  /// Read after the flush: base_version, today's stops, role.
  var trip: () -> Loci_Trip_TripDraft
  var isOffline: () -> Bool
  var recentReading: () -> CLLocation?
  /// Pending reorder saves, then kept ticks.
  var flush: () async -> Void
  var adopt: (_ trip: Loci_Trip_TripDraft, _ changed: Set<String>) async -> Void

  /// The host's copy of the chips' day, if the trip still has it.
  var day: Loci_Trip_TripDay? { trip().days.first { $0.id == dayID } }
}

extension FixDayHost {
  /// A host with no live-day screen behind it (the Today band, the trip editor): no
  /// reading, and `flush` sends only this trip's kept ticks.
  static func outside(
    trip: @escaping () -> Loci_Trip_TripDraft,
    dayID: String,
    isOffline: @escaping () -> Bool,
    adopt: @escaping (Loci_Trip_TripDraft) async -> Void,
    outbox: StopMarkOutbox = StopMarkOutbox(),
    marks: StopMarkClient = .live,
    accountID: @escaping () -> String = { AuthSessionManager.shared.currentUserID ?? "" }
  ) -> FixDayHost {
    FixDayHost(
      tripID: trip().id,
      dayID: dayID,
      trip: trip,
      isOffline: isOffline,
      recentReading: { nil },
      flush: { _ = await outbox.flush(accountID: accountID(), tripID: trip().id, using: marks) },
      adopt: { next, _ in await adopt(next) }
    )
  }
}

/// One Fix my day run at a time: the chips' state, from the tap to the result row.
@MainActor @Observable final class FixDayController {
  nonisolated enum Phase: Equatable, Sendable {
    case idle, picking(selected: String?), working(Loci_Trip_FixReason)
    /// Result row: summary, why lines, Undo.
    case done(TripEditModel)
    /// One inline line: server text or a §4 line.
    case said(String)
    /// Switched off mid-session.
    case unavailable
  }

  private(set) var phase: Phase = .idle
  private(set) var preselected: Loci_Trip_FixReason?

  // No stored host: the view holds this controller in @State across renders, while the host
  // (and the trip value a band or editor host captures) changes with every render. Each call
  // takes the host the view has now.
  @ObservationIgnored private let client: FixDayClient
  @ObservationIgnored private let position: FixDayPosition
  @ObservationIgnored private let entitlements: EntitlementsStore
  @ObservationIgnored private let apply: @MainActor (TripEditModel) async -> Void
  @ObservationIgnored private let capture: @MainActor (AnalyticsEvent, [String: Any]) -> Void
  @ObservationIgnored private let newRequestID: () -> String
  @ObservationIgnored private let now: () -> Date

  init(
    client: FixDayClient = .live,
    position: FixDayPosition = .live,
    entitlements: EntitlementsStore = .shared,
    apply: @escaping @MainActor (TripEditModel) async -> Void = { await TripEditApplier.live.applied($0) },
    capture: @escaping @MainActor (AnalyticsEvent, [String: Any]) -> Void = { Analytics.capture($0, $1) },
    newRequestID: @escaping () -> String = { UUID().uuidString.lowercased() },
    now: @escaping () -> Date = Date.init
  ) {
    self.client = client
    self.position = position
    self.entitlements = entitlements
    self.apply = apply
    self.capture = capture
    self.newRequestID = newRequestID
    self.now = now
  }

  var isWorking: Bool {
    if case .working = phase { return true }
    return false
  }

  /// `.closed` opens the picker on the first open stop; the others run.
  func tap(_ reason: Loci_Trip_FixReason, host: FixDayHost) async {
    guard !isWorking, let role = role(host) else { return }
    preselected = nil
    if reason == .closed, let first = openStops(host).first {
      guard !host.isOffline() else {
        phase = .said(TripEditCopy.fixOffline)
        return
      }
      phase = .picking(selected: first.id)
      return
    }
    // No open stop to pick: it goes without one, as on web.
    await run(reason, stopID: nil, role: role, host: host)
  }

  func select(stopID: String) {
    guard case .picking = phase else { return }
    phase = .picking(selected: stopID)
  }

  /// "Fix it": the chosen stop while it is still open, else the first open one.
  /// With none open the picker closes and nothing is sent.
  func confirmClosed(host: FixDayHost) async {
    guard case .picking(let selected) = phase, let role = role(host) else { return }
    guard let stopID = resolve(selected, host: host) else {
      phase = .idle
      return
    }
    await run(.closed, stopID: stopID, role: role, host: host)
  }

  func cancelPicking() {
    guard case .picking = phase else { return }
    phase = .idle
    preselected = nil
  }

  /// From a link: chooses the chip, and for "closed" opens the picker. Never sends.
  func preselect(_ link: FixPreselect, host: FixDayHost) {
    guard !isWorking, role(host) != nil else { return }
    preselected = link.reason
    if link.reason == .closed, let stopID = resolve(link.stopID, host: host) {
      phase = .picking(selected: stopID)
    }
  }

  func dismiss() {
    guard !isWorking else { return }
    phase = .idle
    preselected = nil
  }

  // MARK: One run

  private func role(_ host: FixDayHost) -> FixDayRole? {
    guard let day = host.day else { return nil }
    return FixDayGate.role(trip: host.trip(), day: day, switchOn: entitlements.fixMyDay, now: now())
  }

  private func openStops(_ host: FixDayHost) -> [Loci_Trip_TripStop] {
    host.day.map(FixDayGate.openStops) ?? []
  }

  private func resolve(_ stopID: String?, host: FixDayHost) -> String? {
    let open = openStops(host)
    if let stopID, open.contains(where: { $0.id == stopID }) { return stopID }
    return open.first?.id
  }

  private func run(_ reason: Loci_Trip_FixReason, stopID: String?, role: FixDayRole, host: FixDayHost) async {
    guard !isWorking else { return }
    guard !host.isOffline() else {
      phase = .said(TripEditCopy.fixOffline)
      return
    }
    phase = .working(reason)
    capture(.fixDayRequested, ["reason": Self.name(reason), "role": role.name])
    let (outcome, changes) =
      switch role {
      case .owner: await fix(reason, stopID: stopID, host: host)
      case .coPlanner: await suggest(reason, stopID: stopID, host: host)
      }
    // A cancelled run has nothing to report.
    guard let outcome else { return }
    capture(.fixDayAnswered, ["reason": Self.name(reason), "role": role.name, "outcome": outcome, "changes": changes])
  }

  private func fix(_ reason: Loci_Trip_FixReason, stopID: String?, host: FixDayHost) async -> (String?, Int) {
    await host.flush()
    guard !host.isOffline() else {
      phase = .said(TripEditCopy.fixOffline)
      return ("offline", 0)
    }
    let coordinate = await position.read(recent: host.recentReading(), now: now())
    var requestID = newRequestID()
    let send = { (version: Int64, requestID: String) async throws(FixDayError) -> Loci_Trip_FixDayResponse in
      let request = FixDayClient.request(
        tripID: host.tripID,
        dayID: host.dayID,
        reason: reason,
        stopID: stopID,
        position: coordinate,
        baseVersion: version,
        requestID: requestID
      )
      return try await self.client.fix(request)
    }
    let response: Loci_Trip_FixDayResponse
    do throws(FixDayError) {
      do throws(FixDayError) {
        response = try await send(host.trip().version, requestID)
      } catch .conflict {
        let fresh = try await client.trip(host.tripID)
        await host.adopt(fresh, [])
        requestID = newRequestID()
        response = try await send(fresh.version, requestID)
      }
    } catch {
      return (said(error), 0)
    }
    let model = TripEditModel(fix: response, tripID: host.tripID, dayID: host.dayID, key: "fix:" + requestID)
    guard model.state == .applied, response.hasTrip else {
      phase = .said(TripEditCopy.server(response.summary, else: TripEditCopy.fixFailed))
      return ("nothing", 0)
    }
    // The server has changed the trip: from here on nothing the host does undoes the result row.
    await host.adopt(response.trip, Set(response.changes.map(\.stopID)))
    await apply(model)
    phase = .done(model)
    return ("applied", response.changes.count)
  }

  /// A co-planner's fix goes to the owner: no flush, no position, and a conflict is final.
  private func suggest(_ reason: Loci_Trip_FixReason, stopID: String?, host: FixDayHost) async -> (String?, Int) {
    let proposal = FixDayClient.proposal(
      tripID: host.tripID,
      dayID: host.dayID,
      reason: reason,
      stopID: stopID,
      baseVersion: host.trip().version
    )
    do throws(FixDayError) {
      _ = try await client.propose(proposal)
    } catch {
      return (said(error), 0)
    }
    phase = .said(TripEditCopy.fixProposalSent)
    return ("sent", 0)
  }

  /// Sets the phase for a failed run and names its outcome; nil when it was cancelled.
  private func said(_ error: FixDayError) -> String? {
    switch error {
    case .limit(let text):
      phase = .said(text)
      return "limit"
    case .conflict:
      phase = .said(TripEditCopy.fixConflict)
      return "conflict"
    case .switchedOff:
      entitlements.noteFixMyDayUnavailable()
      phase = .unavailable
      return "off"
    case .notToday:
      phase = .said(TripEditCopy.fixNotToday)
      return "not_today"
    case .offline:
      phase = .said(TripEditCopy.fixOffline)
      return "offline"
    case .cancelled:
      phase = .idle
      return nil
    case .other:
      phase = .said(TripEditCopy.fixFailed)
      return "failed"
    }
  }

  /// The analytics name of a chip.
  static func name(_ reason: Loci_Trip_FixReason) -> String {
    switch reason {
    case .runningLate: "late"
    case .raining: "rain"
    case .closed: "closed"
    case .cutOne: "cut"
    default: "unknown"
    }
  }

  #if DEBUG
    /// Previews only: a phase without a run.
    func previewPhase(_ phase: Phase, preselected: Loci_Trip_FixReason? = nil) {
      self.phase = phase
      self.preselected = preselected
    }
  #endif
}
