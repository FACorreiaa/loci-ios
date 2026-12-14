import Connect
import CoreLocation
import Foundation
import LociConnectProto
import SwiftProtobuf
import Synchronization
import Testing

@testable import loci

/// What the fake client was asked and how it answers, shared by its
/// `@Sendable` closures and the test. `steps` interleaves with the host's log.
private final class FakeFixServer: Sendable {
  private struct State {
    var steps: [String] = []
    var fixes: [Loci_Trip_FixDayRequest] = []
    var proposals: [Loci_Chat_ProposeTripChangeRequest] = []
    var tripReads: [String] = []
    var fixAnswers: [Result<Loci_Trip_FixDayResponse, FixDayError>] = []
    var proposeAnswers: [Result<Loci_Chat_ActionProposal, FixDayError>] = []
    var fresh = Loci_Trip_TripDraft()
  }

  private let state = Mutex(State())
  /// When set, every fix waits here before it answers.
  let gate: Gate?
  /// Every `trip` read fails, as offline.
  let failsTripReads: Bool

  init(gate: Gate? = nil, failsTripReads: Bool = false) {
    self.gate = gate
    self.failsTripReads = failsTripReads
  }

  var steps: [String] { state.withLock { $0.steps } }
  var fixes: [Loci_Trip_FixDayRequest] { state.withLock { $0.fixes } }
  var proposals: [Loci_Chat_ProposeTripChangeRequest] { state.withLock { $0.proposals } }
  var tripReads: [String] { state.withLock { $0.tripReads } }

  func step(_ name: String) { state.withLock { $0.steps.append(name) } }
  func answerFix(_ answers: Result<Loci_Trip_FixDayResponse, FixDayError>...) { state.withLock { $0.fixAnswers += answers } }
  func answerPropose(_ answers: Result<Loci_Chat_ActionProposal, FixDayError>...) { state.withLock { $0.proposeAnswers += answers } }
  func refetchGives(_ trip: Loci_Trip_TripDraft) { state.withLock { $0.fresh = trip } }

  var client: FixDayClient {
    FixDayClient(
      fix: { request throws(FixDayError) in
        let answer = self.state.withLock { state in
          state.steps.append("fix")
          state.fixes.append(request)
          return state.fixAnswers.isEmpty ? .failure(.other) : state.fixAnswers.removeFirst()
        }
        if let gate = self.gate { await gate.pass() }
        return try answer.get()
      },
      propose: { request throws(FixDayError) in
        let answer = self.state.withLock { state in
          state.steps.append("propose")
          state.proposals.append(request)
          return state.proposeAnswers.isEmpty ? .success(Loci_Chat_ActionProposal()) : state.proposeAnswers.removeFirst()
        }
        return try answer.get()
      },
      trip: { id throws(FixDayError) in
        let fresh = self.state.withLock { state in
          state.steps.append("trip")
          state.tripReads.append(id)
          return state.fresh
        }
        if self.failsTripReads { throw .offline }
        return fresh
      }
    )
  }
}

/// The screen the chips sit on: its trip, its connection and its log.
@MainActor private final class FakeHost {
  var trip: Loci_Trip_TripDraft
  var offline = false
  /// Set on the co-planner host: a co-planner never flushes.
  var flushIsAnIssue = false
  /// What the host does after it adopts, standing in for a host that breaks.
  var afterAdopt: (() -> Void)?
  private(set) var adopted: [(version: Int64, changed: Set<String>)] = []
  private let server: FakeFixServer

  init(_ trip: Loci_Trip_TripDraft, server: FakeFixServer) {
    self.trip = trip
    self.server = server
  }

  var host: FixDayHost {
    FixDayHost(
      tripID: trip.id,
      dayID: "d1",
      trip: { self.trip },
      isOffline: { self.offline },
      recentReading: { nil },
      flush: {
        if self.flushIsAnIssue { Issue.record("a co-planner's fix must not flush") }
        self.server.step("flush")
        if self.trip.version == 3 { self.trip.version = 4 }
      },
      adopt: { trip, changed in
        self.server.step("adopt")
        self.adopted.append((trip.version, changed))
        self.trip = trip
        self.afterAdopt?()
      }
    )
  }
}

/// The controller's outputs: applied edits, analytics, request ids.
@MainActor private final class Outputs {
  var applied: [TripEditModel] = []
  var events: [(event: AnalyticsEvent, properties: [String: Any])] = []
  private var ids = 0

  func newID() -> String {
    ids += 1
    return "r\(ids)"
  }

  var answered: [[String: Any]] { events.filter { $0.event == .fixDayFinished }.map(\.properties) }
  var tapped: [[String: Any]] { events.filter { $0.event == .fixDayTapped }.map(\.properties) }
}

@MainActor @Suite(.serialized)
struct FixDayControllerTests {
  private let now = Date()

  // MARK: Fixtures

  private func dated(_ day: Loci_Trip_TripDay, daysFromNow offset: Int = 0, travel: Bool = false) -> Loci_Trip_TripDay {
    var day = day
    let when = now.addingTimeInterval(TimeInterval(offset * 86_400))
    day.date = Google_Protobuf_Timestamp(date: DayTimeline.utcMidnight(ofDayContaining: when) ?? when)
    day.travelDay = travel
    return day
  }

  /// Stops [a DONE, b OPEN, c OPEN] on d1, dated today.
  private var todayStops: [Loci_Trip_TripStop] {
    [LiveDayFixtures.stop("a", status: .done), LiveDayFixtures.stop("b", status: .open), LiveDayFixtures.stop("c", status: .open)]
  }

  private func owned(version: Int64 = 3, stops: [Loci_Trip_TripStop]? = nil, daysFromNow: Int = 0, travel: Bool = false) -> Loci_Trip_TripDraft {
    let day = dated(LiveDayFixtures.day("d1", stops ?? todayStops), daysFromNow: daysFromNow, travel: travel)
    return LiveDayFixtures.trip([day], version: version)
  }

  private func shared(as role: Loci_Trip_TripRole, version: Int64 = 3) -> Loci_Trip_TripDraft {
    var trip = owned(version: version)
    trip.owner = Loci_Social_PublicUser()
    trip.viewerRole = role
    return trip
  }

  private var switchedOn: EntitlementsStore {
    get async {
      var proto = Loci_Entitlement_V1_Entitlements()
      proto.fixMyDay = true
      let answer = proto
      let cache = LocalCache(root: FileManager.default.temporaryDirectory.appending(path: "loci-fixday-\(UUID().uuidString)"))
      let store = EntitlementsStore(cache: cache, fetch: { answer })
      await store.refresh(userID: "u1")
      return store
    }
  }

  private static let noPosition = FixDayPosition(access: { .denied }, fetch: { _ in CLLocationCoordinate2D(latitude: 0, longitude: 0) })

  private func controller(
    _ server: FakeFixServer,
    _ outputs: Outputs,
    entitlements: EntitlementsStore,
    position: FixDayPosition = noPosition,
    client: FixDayClient? = nil,
    accountID: @escaping () -> String = { "u1" }
  ) -> FixDayController {
    FixDayController(
      client: client ?? server.client,
      position: position,
      entitlements: entitlements,
      apply: { outputs.applied.append($0) },
      capture: { outputs.events.append(($0, $1)) },
      newRequestID: { outputs.newID() },
      now: { now },
      accountID: accountID
    )
  }

  private func change(_ kind: Loci_Trip_FixChangeKind, _ stopID: String, new: String = "", why: String) -> Loci_Trip_FixChange {
    var change = Loci_Trip_FixChange()
    change.kind = kind
    change.stopID = stopID
    change.newStopID = new
    change.why = why
    change.hoursUnverified = !new.isEmpty
    return change
  }

  /// Skipped b, replaced c with c2: the trip at v5.
  private var appliedResponse: Loci_Trip_FixDayResponse {
    var response = Loci_Trip_FixDayResponse()
    let stops = [LiveDayFixtures.stop("a", status: .done), LiveDayFixtures.stop("b", status: .skipped), LiveDayFixtures.stop("c2", status: .open)]
    response.trip = owned(version: 5, stops: stops)
    response.changes = [change(.skipped, "b", why: "Skipped B to save time."), change(.replaced, "c", new: "c2", why: "C is closed; C2 is open.")]
    response.summary = "Skipped B and swapped C."
    response.priorVersion = 4
    response.appliedVersion = 5
    return response
  }

  private var nothingToDo: Loci_Trip_FixDayResponse {
    var response = Loci_Trip_FixDayResponse()
    response.nothingToDo = true
    response.summary = "You're on time. Nothing to fix."
    response.priorVersion = 4
    response.appliedVersion = 4
    return response
  }

  // MARK: The gate

  @Test func noChipsWithTheSwitchOffOnATravelDayOrForAViewer() {
    let today = owned().days[0]
    #expect(FixDayGate.role(trip: owned(), day: today, switchOn: false, now: now) == nil)
    let travel = owned(travel: true)
    #expect(FixDayGate.role(trip: travel, day: travel.days[0], switchOn: true, now: now) == nil)
    #expect(FixDayGate.role(trip: shared(as: .viewer), day: today, switchOn: true, now: now) == nil)
    let tomorrow = owned(daysFromNow: 1)
    #expect(FixDayGate.role(trip: tomorrow, day: tomorrow.days[0], switchOn: true, now: now) == nil)
    #expect(FixDayGate.role(trip: shared(as: .coPlanner), day: today, switchOn: true, now: now) == .coPlanner)
    #expect(FixDayGate.role(trip: owned(), day: today, switchOn: true, now: now) == .owner)
  }

  @Test func theRoleIsNeverDefaultedToOwner() {
    let today = owned().days[0]
    // A trip someone shared, read with no role: no chips.
    #expect(FixDayGate.role(trip: shared(as: .unspecified), day: today, switchOn: true, now: now) == nil)
    // The traveller's own trip from a write that left the role out: still theirs.
    var own = owned()
    own.viewerRole = .unspecified
    #expect(FixDayGate.role(trip: own, day: today, switchOn: true, now: now) == .owner)
  }

  @Test func theGateReadsTheTripsOwnCopyOfTheDay() {
    // A host's day value that the trip has since made a travel day, or no longer has.
    let stale = owned().days[0]
    #expect(FixDayGate.role(trip: owned(travel: true), day: stale, switchOn: true, now: now) == nil)
    var gone = owned()
    gone.days[0].id = "d9"
    #expect(FixDayGate.role(trip: gone, day: stale, switchOn: true, now: now) == nil)
  }

  @Test func openStopsAreTheOpenOrUnspecifiedOnesInOrder() {
    let day = LiveDayFixtures.day(
      "d1",
      [
        LiveDayFixtures.stop("a", status: .done), LiveDayFixtures.stop("b"), LiveDayFixtures.stop("c", status: .skipped),
        LiveDayFixtures.stop("d", status: .open),
      ]
    )
    #expect(FixDayGate.openStops(day).map(\.id) == ["b", "d"])
  }

  // MARK: The owner's fix

  @Test func closedOpensThePickerOnTheNextOpenStop() async {
    let server = FakeFixServer()
    let host = FakeHost(owned(), server: server)
    let sut = controller(server, Outputs(), entitlements: await switchedOn)
    await sut.tap(.closed, host: host.host)
    #expect(sut.phase == .picking(selected: "b"))
    #expect(server.steps.isEmpty)
  }

  @Test func fixItSendsTheChosenStopWhileItIsOpenElseTheNextOpenOne() async {
    let server = FakeFixServer()
    server.answerFix(.success(nothingToDo), .success(nothingToDo))
    let host = FakeHost(owned(), server: server)
    let sut = controller(server, Outputs(), entitlements: await switchedOn)

    await sut.tap(.closed, host: host.host)
    sut.select(stopID: "c")
    #expect(sut.phase == .picking(selected: "c"))
    await sut.confirmClosed(host: host.host)
    #expect(server.fixes.last?.stopID == "c")
    #expect(server.fixes.last?.reason == .closed)

    await sut.tap(.closed, host: host.host)
    sut.select(stopID: "c")
    host.trip.days[0].stops[2].status = .done  // c was ticked while the picker was open
    await sut.confirmClosed(host: host.host)
    #expect(server.fixes.last?.stopID == "b")
  }

  @Test func fixItWithNoOpenStopLeftClosesThePickerAndSendsNothing() async {
    let server = FakeFixServer()
    let host = FakeHost(owned(), server: server)
    let sut = controller(server, Outputs(), entitlements: await switchedOn)
    await sut.tap(.closed, host: host.host)
    host.trip.days[0].stops[1].status = .done
    host.trip.days[0].stops[2].status = .skipped
    await sut.confirmClosed(host: host.host)
    #expect(sut.phase == .idle)
    #expect(server.steps.isEmpty)
  }

  @Test func closedWithNoOpenStopIsDisabledAndSendsNothing() async {
    let server = FakeFixServer()
    server.answerFix(.success(nothingToDo))
    let trip = owned(stops: [LiveDayFixtures.stop("a", status: .done), LiveDayFixtures.stop("b", status: .skipped)])
    #expect(!FixDayGate.offers(.closed, day: trip.days[0]))
    #expect(FixDayGate.offers(.runningLate, day: trip.days[0]))
    #expect(FixDayGate.offers(.closed, day: owned().days[0]))
    let host = FakeHost(trip, server: server)
    let sut = controller(server, Outputs(), entitlements: await switchedOn)
    await sut.tap(.closed, host: host.host)
    #expect(sut.phase == .idle)
    #expect(server.steps.isEmpty)
  }

  @Test func pickingStateChangesOnlyWhilePicking() async {
    let server = FakeFixServer()
    let host = FakeHost(owned(), server: server)
    let sut = controller(server, Outputs(), entitlements: await switchedOn)
    sut.select(stopID: "c")
    #expect(sut.phase == .idle)
    await sut.confirmClosed(host: host.host)
    #expect(server.steps.isEmpty)
    await sut.tap(.closed, host: host.host)
    sut.cancelPicking()
    #expect(sut.phase == .idle)
  }

  @Test func aFixReadsTheVersionAfterTheFlushAndSendsTheZone() async throws {
    let server = FakeFixServer()
    server.answerFix(.success(nothingToDo))
    let host = FakeHost(owned(), server: server)
    let sut = controller(server, Outputs(), entitlements: await switchedOn)
    await sut.tap(.runningLate, host: host.host)
    #expect(server.steps == ["flush", "fix"])
    let sent = try #require(server.fixes.first)
    #expect(sent.baseVersion == 4)
    #expect(sent.dayID == "d1")
    #expect(sent.tripID == "t1")
    #expect(sent.reason == .runningLate)
    #expect(sent.timezone == TimeZone.current.identifier)
    #expect(!sent.hasLatitude)
    #expect(!sent.hasStopID)
  }

  @Test func anAppliedFixAdoptsAppliesAndShowsTheRow() async throws {
    let server = FakeFixServer()
    server.answerFix(.success(appliedResponse))
    let host = FakeHost(owned(), server: server)
    let outputs = Outputs()
    let sut = controller(server, outputs, entitlements: await switchedOn)
    await sut.tap(.raining, host: host.host)
    #expect(server.steps == ["flush", "fix", "adopt"])
    #expect(host.adopted.count == 1)
    #expect(host.adopted.first?.version == 5)
    #expect(host.adopted.first?.changed == ["b", "c"])
    let model = try #require(outputs.applied.first)
    #expect(outputs.applied.count == 1)
    #expect(model.key == "fix:r1")
    #expect(model.isFix)
    #expect(sut.phase == .done(model))
  }

  @Test func aResultSurvivesAHostErrorAfterTheFix() async throws {
    let server = FakeFixServer()
    server.answerFix(.success(appliedResponse))
    let host = FakeHost(owned(), server: server)
    // The host loses its connection and its copy of the day while it adopts.
    host.afterAdopt = {
      host.offline = true
      host.trip.days = []
    }
    let outputs = Outputs()
    let sut = controller(server, outputs, entitlements: await switchedOn)
    await sut.tap(.raining, host: host.host)
    let model = try #require(outputs.applied.first)
    #expect(sut.phase == .done(model))
    #expect(outputs.answered.last?["outcome"] as? String == "applied")
  }

  @Test func eachTapUsesTheHostItIsGiven() async {
    let server = FakeFixServer()
    server.answerFix(.success(nothingToDo), .success(nothingToDo))
    let first = FakeHost(owned(version: 3), server: server)
    let second = FakeHost(owned(version: 9), server: server)
    let sut = controller(server, Outputs(), entitlements: await switchedOn)
    await sut.tap(.runningLate, host: first.host)
    await sut.tap(.runningLate, host: second.host)
    #expect(server.fixes.map(\.baseVersion) == [4, 9])
  }

  @Test func nothingToDoShowsTheServerTextAndNoToast() async {
    let server = FakeFixServer()
    server.answerFix(.success(nothingToDo))
    let host = FakeHost(owned(), server: server)
    let outputs = Outputs()
    let sut = controller(server, outputs, entitlements: await switchedOn)
    await sut.tap(.runningLate, host: host.host)
    #expect(sut.phase == .said("You're on time. Nothing to fix."))
    #expect(outputs.applied.isEmpty)
    #expect(host.adopted.isEmpty)
    #expect(outputs.answered.last?["outcome"] as? String == "nothing")
  }

  @Test func aConflictRefetchesAndRetriesOnce() async throws {
    let server = FakeFixServer()
    server.answerFix(.failure(.conflict), .success(appliedResponse))
    server.refetchGives(owned(version: 6))
    let host = FakeHost(owned(), server: server)
    let outputs = Outputs()
    let sut = controller(server, outputs, entitlements: await switchedOn)
    await sut.tap(.cutOne, host: host.host)
    #expect(server.steps == ["flush", "fix", "trip", "adopt", "fix", "adopt"])
    #expect(server.tripReads == ["t1"])
    #expect(host.adopted.first?.version == 6)
    #expect(host.adopted.first?.changed.isEmpty == true)
    #expect(server.fixes.map(\.baseVersion) == [4, 6])
    #expect(server.fixes[0].requestID != server.fixes[1].requestID)
    let model = try #require(outputs.applied.first)
    #expect(model.key == "fix:" + server.fixes[1].requestID)
    #expect(sut.phase == .done(model))
  }

  @Test func aSecondConflictSaysTheTripChanged() async {
    let server = FakeFixServer()
    server.answerFix(.failure(.conflict), .failure(.conflict))
    server.refetchGives(owned(version: 6))
    let host = FakeHost(owned(), server: server)
    let outputs = Outputs()
    let sut = controller(server, outputs, entitlements: await switchedOn)
    await sut.tap(.cutOne, host: host.host)
    #expect(sut.phase == .said("This trip changed. Try again."))
    #expect(server.fixes.count == 2)
    #expect(outputs.answered.last?["outcome"] as? String == "conflict")
  }

  @Test func theCapShowsTheLimitMessageOnly() async {
    let server = FakeFixServer()
    server.answerFix(.failure(.limit(TripEditCopy.editLimitFallback)))
    let host = FakeHost(owned(), server: server)
    let outputs = Outputs()
    let sut = controller(server, outputs, entitlements: await switchedOn)
    await sut.tap(.runningLate, host: host.host)
    #expect(sut.phase == .said(TripEditCopy.editLimitFallback))
    #expect(outputs.answered.last?["outcome"] as? String == "cap")
  }

  @Test func offlineSendsNothing() async {
    let server = FakeFixServer()
    let host = FakeHost(owned(), server: server)
    host.offline = true
    let outputs = Outputs()
    let sut = controller(server, outputs, entitlements: await switchedOn)
    await sut.tap(.runningLate, host: host.host)
    #expect(sut.phase == .said("Fix my day needs a connection."))
    #expect(server.steps.isEmpty)
    #expect(outputs.events.isEmpty)
  }

  @Test func offlineAfterTheFlushSendsNothing() async {
    let server = FakeFixServer()
    let host = FakeHost(owned(), server: server)
    let outputs = Outputs()
    let sut = controller(server, outputs, entitlements: await switchedOn)
    var flushing = host.host
    let flush = flushing.flush
    flushing.flush = {
      await flush()
      host.offline = true
    }
    await sut.tap(.runningLate, host: flushing)
    #expect(sut.phase == .said(TripEditCopy.fixOffline))
    #expect(server.steps == ["flush"])
    #expect(outputs.answered.last?["outcome"] as? String == "offline")
  }

  @Test func switchedOffHoldsTheEntitlementOff() async {
    let server = FakeFixServer()
    server.answerFix(.failure(.switchedOff))
    let host = FakeHost(owned(), server: server)
    let entitlements = await switchedOn
    let outputs = Outputs()
    let sut = controller(server, outputs, entitlements: entitlements)
    await sut.tap(.runningLate, host: host.host)
    #expect(sut.phase == .unavailable)
    #expect(entitlements.fixMyDay == false)
    #expect(outputs.answered.last?["outcome"] as? String == "off")
  }

  @Test func notTodaySaysSoAndChipsStay() async {
    let server = FakeFixServer()
    server.answerFix(.failure(.notToday), .success(nothingToDo))
    let host = FakeHost(owned(), server: server)
    let outputs = Outputs()
    let sut = controller(server, outputs, entitlements: await switchedOn)
    await sut.tap(.runningLate, host: host.host)
    #expect(sut.phase == .said("Fix my day only works on today's plan."))
    #expect(outputs.answered.last?["outcome"] as? String == "refused")
    await sut.tap(.runningLate, host: host.host)
    #expect(server.fixes.count == 2)
  }

  @Test func anotherRefusalSaysTheFixFailed() async {
    let server = FakeFixServer()
    server.answerFix(.failure(.other))
    let host = FakeHost(owned(), server: server)
    let outputs = Outputs()
    let sut = controller(server, outputs, entitlements: await switchedOn)
    await sut.tap(.runningLate, host: host.host)
    #expect(sut.phase == .said("Couldn't fix the day. Nothing was changed."))
    #expect(outputs.answered.last?["outcome"] as? String == "failed")
  }

  /// Web's sayError: an InvalidArgument other than "today only" is a refusal, shown as the failed line.
  @Test func aRefusedFixShowsItsLineAndReportsRefused() async {
    let server = FakeFixServer()
    server.answerFix(.failure(.refused(TripEditCopy.fixFailed)))
    let host = FakeHost(owned(), server: server)
    let outputs = Outputs()
    let sut = controller(server, outputs, entitlements: await switchedOn)
    await sut.tap(.runningLate, host: host.host)
    #expect(sut.phase == .said(TripEditCopy.fixFailed))
    #expect(outputs.answered.last?["outcome"] as? String == "refused")
  }

  @Test func aCancelledFixGoesBackToIdle() async {
    let server = FakeFixServer()
    server.answerFix(.failure(.cancelled))
    let host = FakeHost(owned(), server: server)
    let sut = controller(server, Outputs(), entitlements: await switchedOn)
    await sut.tap(.runningLate, host: host.host)
    #expect(sut.phase == .idle)
  }

  @Test func aTapWhileWorkingSendsNothing() async {
    let gate = Gate()
    await gate.hold()
    let server = FakeFixServer(gate: gate)
    server.answerFix(.success(nothingToDo), .success(nothingToDo))
    let host = FakeHost(owned(), server: server)
    let sut = controller(server, Outputs(), entitlements: await switchedOn)
    let running = Task { await sut.tap(.runningLate, host: host.host) }
    await gate.arrived(1)
    #expect(sut.phase == .working(.runningLate))
    await sut.tap(.cutOne, host: host.host)
    await sut.tap(.closed, host: host.host)
    sut.dismiss()
    #expect(sut.phase == .working(.runningLate))
    await gate.open()
    await running.value
    #expect(server.fixes.count == 1)
  }

  @Test func aTapWithNoRoleDoesNothing() async {
    let server = FakeFixServer()
    let outputs = Outputs()
    let sut = controller(server, outputs, entitlements: await switchedOn)
    for trip in [shared(as: .viewer), shared(as: .unspecified), owned(daysFromNow: 1)] {
      let host = FakeHost(trip, server: server)
      await sut.tap(.runningLate, host: host.host)
      await sut.tap(.closed, host: host.host)
      #expect(sut.phase == .idle)
    }
    let off = controller(server, outputs, entitlements: EntitlementsStore(cache: .shared, fetch: { Loci_Entitlement_V1_Entitlements() }))
    await off.tap(.runningLate, host: FakeHost(owned(), server: server).host)
    #expect(off.phase == .idle)
    #expect(server.steps.isEmpty)
    #expect(outputs.events.isEmpty)
  }

  // MARK: The co-planner's suggestion

  private var noPositionForACoPlanner: FixDayPosition {
    FixDayPosition(
      access: {
        Issue.record("a co-planner's fix must not read the position")
        return .granted
      },
      fetch: { _ in
        Issue.record("a co-planner's fix must not fetch the position")
        return CLLocationCoordinate2D(latitude: 0, longitude: 0)
      }
    )
  }

  @Test func aCoPlannerSuggestsWithTheZoneAndNoPosition() async throws {
    let server = FakeFixServer()
    let host = FakeHost(shared(as: .coPlanner), server: server)
    host.flushIsAnIssue = true
    let outputs = Outputs()
    let sut = controller(server, outputs, entitlements: await switchedOn, position: noPositionForACoPlanner)
    await sut.tap(.raining, host: host.host)
    #expect(server.steps == ["propose"])
    let sent = try #require(server.proposals.first)
    #expect(sent.action.fixDay.reason == .raining)
    #expect(sent.action.fixDay.dayID == "d1")
    #expect(sent.timezone == TimeZone.current.identifier)
    #expect(sent.baseVersion == 3)
    #expect(sut.phase == .said("Sent to the trip's planner."))
    #expect(outputs.answered.last?["outcome"] as? String == "sent")
    #expect(outputs.tapped.last?["role"] as? String == "co_planner")
  }

  @Test func aCoPlannerConflictSaysTheTripChangedWithoutARefetch() async {
    let server = FakeFixServer()
    server.answerPropose(.failure(.conflict))
    let host = FakeHost(shared(as: .coPlanner), server: server)
    host.flushIsAnIssue = true
    let outputs = Outputs()
    let sut = controller(server, outputs, entitlements: await switchedOn, position: noPositionForACoPlanner)
    await sut.tap(.raining, host: host.host)
    #expect(sut.phase == .said(TripEditCopy.fixConflict))
    #expect(server.steps == ["propose"])
    #expect(server.tripReads.isEmpty)
    #expect(host.adopted.isEmpty)
    #expect(outputs.answered.last?["outcome"] as? String == "conflict")
  }

  @Test func aCoPlannerSuggestionThatIsUnimplementedHoldsTheSwitchOff() async {
    let server = FakeFixServer()
    server.answerPropose(.failure(.switchedOff))
    let host = FakeHost(shared(as: .coPlanner), server: server)
    host.flushIsAnIssue = true
    let entitlements = await switchedOn
    let sut = controller(server, Outputs(), entitlements: entitlements, position: noPositionForACoPlanner)
    await sut.tap(.raining, host: host.host)
    #expect(sut.phase == .unavailable)
    #expect(entitlements.fixMyDay == false)
  }

  // MARK: Analytics and links

  @Test func analyticsCarryTheReasonAndCountsOnly() async {
    let server = FakeFixServer()
    server.answerFix(.success(appliedResponse), .failure(.other))
    let host = FakeHost(owned(), server: server)
    let outputs = Outputs()
    let position = FixDayPosition(access: { .granted }, fetch: { _ in CLLocationCoordinate2D(latitude: 38.71, longitude: -9.14) })
    let sut = controller(server, outputs, entitlements: await switchedOn, position: position)
    await sut.tap(.raining, host: host.host)
    await sut.tap(.cutOne, host: host.host)
    #expect(server.fixes.first?.hasLatitude == true)
    #expect(outputs.events.map(\.event) == [.fixDayTapped, .fixDayFinished, .fixDayTapped, .fixDayFinished])
    // Web's keys exactly (fix-day-controller.ts:150,245): tapped has no outcome, finished has no role.
    for properties in outputs.tapped { #expect(Set(properties.keys) == ["reason", "role"]) }
    for properties in outputs.answered { #expect(Set(properties.keys) == ["reason", "outcome", "changes"]) }
    for (_, properties) in outputs.events { #expect(!properties.values.contains { $0 is Double }) }
    #expect(outputs.tapped[0]["reason"] as? String == "raining")
    #expect(outputs.tapped[0]["role"] as? String == "owner")
    #expect(outputs.answered[0]["changes"] as? Int == 2)
    #expect(outputs.answered[0]["outcome"] as? String == "applied")
    #expect(outputs.answered[1]["reason"] as? String == "cut_one")
    #expect(outputs.answered[1]["changes"] as? Int == 0)
  }

  /// Final review 5: web's event names and chip values (analytics.ts:106-111, api/fix-day.ts FixChip).
  @Test func theFixEventsAndReasonsAreWebs() {
    #expect(AnalyticsEvent.fixDayTapped.rawValue == "fix_day_tapped")
    #expect(AnalyticsEvent.fixDayFinished.rawValue == "fix_day_finished")
    let reasons: [Loci_Trip_FixReason] = [.runningLate, .raining, .closed, .cutOne]
    #expect(reasons.map(FixDayController.name) == ["running_late", "raining", "closed", "cut_one"])
  }

  @Test func aLinkPreselectsAndSendsNothing() async {
    let server = FakeFixServer()
    let host = FakeHost(owned(), server: server)
    let sut = controller(server, Outputs(), entitlements: await switchedOn)
    sut.preselect(FixPreselect(reason: .closed, stopID: "c"), host: host.host)
    #expect(sut.phase == .picking(selected: "c"))
    #expect(sut.preselected == .closed)
    sut.cancelPicking()
    sut.preselect(FixPreselect(reason: .raining, stopID: nil), host: host.host)
    #expect(sut.preselected == .raining)
    #expect(sut.phase == .idle)
    // A closed stop the trip has since ticked: the next open one.
    sut.preselect(FixPreselect(reason: .closed, stopID: "a"), host: host.host)
    #expect(sut.phase == .picking(selected: "b"))
    #expect(server.steps.isEmpty)
  }
}

/// Fix round 1: late links, the closed chip, a fix answered without its trip, the offline line, the switch.
extension FixDayControllerTests {
  @Test func aLinkThatArrivesAfterMountIsFollowedAndSoIsASecondOne() async {
    let server = FakeFixServer()
    let host = FakeHost(owned(), server: server)
    let sut = controller(server, Outputs(), entitlements: await switchedOn)
    // Mounted with no link.
    sut.follow(nil, host: host.host)
    #expect(sut.phase == .idle)
    // A link arrives while the chips show.
    sut.follow(FixPreselect(reason: .closed, stopID: "c"), host: host.host)
    #expect(sut.phase == .picking(selected: "c"))
    sut.cancelPicking()
    // The same link again (a re-render or reappear) is not re-applied.
    sut.follow(FixPreselect(reason: .closed, stopID: "c"), host: host.host)
    #expect(sut.phase == .idle)
    // A second, different link is.
    sut.follow(FixPreselect(reason: .raining, stopID: nil), host: host.host)
    #expect(sut.preselected == .raining)
    sut.follow(FixPreselect(reason: .closed, stopID: "b"), host: host.host)
    #expect(sut.phase == .picking(selected: "b"))
    #expect(server.steps.isEmpty)
  }

  @Test func aLinkBeforeTheChipsHaveARoleWaitsForOne() async {
    let server = FakeFixServer()
    let host = FakeHost(owned(), server: server)
    let entitlements = EntitlementsStore(cache: .shared, fetch: { Loci_Entitlement_V1_Entitlements() })
    let off = controller(server, Outputs(), entitlements: entitlements)
    off.follow(FixPreselect(reason: .raining, stopID: nil), host: host.host)
    #expect(off.preselected == nil)
    let on = controller(server, Outputs(), entitlements: await switchedOn)
    on.follow(FixPreselect(reason: .raining, stopID: nil), host: host.host)
    #expect(on.preselected == .raining)
  }

  @Test func anAppliedFixWithNoTripRefetchesAdoptsAndShowsTheRow() async throws {
    let server = FakeFixServer()
    var response = appliedResponse
    response.clearTrip()
    server.answerFix(.success(response))
    server.refetchGives(appliedResponse.trip)
    let host = FakeHost(owned(), server: server)
    let outputs = Outputs()
    let sut = controller(server, outputs, entitlements: await switchedOn)
    await sut.tap(.raining, host: host.host)
    #expect(server.steps == ["flush", "fix", "trip", "adopt"])
    #expect(host.adopted.first?.version == 5)
    #expect(host.adopted.first?.changed == ["b", "c"])
    let model = try #require(outputs.applied.first)
    #expect(model.canUndo)
    #expect(sut.phase == .done(model))
    #expect(outputs.answered.last?["outcome"] as? String == "applied")
  }

  @Test func anAppliedFixWithNoTripStillShowsTheRowWhenTheRefetchFails() async {
    let server = FakeFixServer(failsTripReads: true)
    var response = appliedResponse
    response.clearTrip()
    server.answerFix(.success(response))
    let host = FakeHost(owned(), server: server)
    let outputs = Outputs()
    let sut = controller(server, outputs, entitlements: await switchedOn)
    await sut.tap(.raining, host: host.host)
    guard case .done(let model) = sut.phase else {
      Issue.record("expected the result row, got \(sut.phase)")
      return
    }
    #expect(model.summary == "Skipped B and swapped C.")
    #expect(host.adopted.isEmpty)
    #expect(outputs.answered.last?["outcome"] as? String == "applied")
  }

  @Test func theOfflineLineShowsOnce() {
    #expect(FixDayController.showsOfflineNote(isOffline: true, phase: .idle))
    #expect(!FixDayController.showsOfflineNote(isOffline: true, phase: .said(TripEditCopy.fixOffline)))
    #expect(FixDayController.showsOfflineNote(isOffline: true, phase: .said(TripEditCopy.fixConflict)))
    #expect(!FixDayController.showsOfflineNote(isOffline: false, phase: .idle))
  }

  @Test func unavailableClearsWhenTheSwitchComesBackOn() async {
    let server = FakeFixServer()
    server.answerFix(.failure(.switchedOff))
    let host = FakeHost(owned(), server: server)
    let entitlements = await switchedOn
    let sut = controller(server, Outputs(), entitlements: entitlements)
    await sut.tap(.runningLate, host: host.host)
    #expect(sut.phase == .unavailable)
    sut.noteSwitch(entitlements.fixMyDay)
    #expect(sut.phase == .unavailable)
    // A fresh answer lifts the hold.
    await entitlements.refresh(userID: "u1")
    sut.noteSwitch(entitlements.fixMyDay)
    #expect(sut.phase == .idle)
  }
}

/// Final review: an Aborted fix, an account switch mid-run, and a link the chips have taken.
extension FixDayControllerTests {
  @Test func anAbortedFixShowsTheServersLineAndIsNotRetried() async {
    let server = FakeFixServer()
    server.answerFix(.failure(FixDayError(TripRPCError(code: .aborted, message: "Still busy with that one."))), .success(appliedResponse))
    let host = FakeHost(owned(), server: server)
    let outputs = Outputs()
    let sut = controller(server, outputs, entitlements: await switchedOn)
    await sut.tap(.runningLate, host: host.host)
    #expect(sut.phase == .said("Still busy with that one."))
    #expect(server.fixes.count == 1 && server.tripReads.isEmpty)
    #expect(outputs.answered.last?["outcome"] as? String == "refused")
  }

  @Test func anAccountSwitchBeforeTheAnswerLandsNothing() async {
    let server = FakeFixServer()
    server.answerFix(.success(appliedResponse))
    let host = FakeHost(owned(), server: server)
    let outputs = Outputs()
    let account = Mutex("u1")
    var client = server.client
    let fix = client.fix
    client.fix = { request throws(FixDayError) in
      account.withLock { $0 = "u2" }
      return try await fix(request)
    }
    let sut = controller(server, outputs, entitlements: await switchedOn, client: client, accountID: { account.withLock { $0 } })
    await sut.tap(.runningLate, host: host.host)
    #expect(server.fixes.count == 1)
    #expect(host.adopted.isEmpty && outputs.applied.isEmpty)
    #expect(sut.phase == .idle)
    #expect(outputs.tapped.count == 1 && outputs.answered.isEmpty)
  }

  @Test func anAccountSwitchDuringTheConflictReadAdoptsNothing() async {
    let server = FakeFixServer()
    server.answerFix(.failure(.conflict), .success(appliedResponse))
    server.refetchGives(owned(version: 4))
    let host = FakeHost(owned(), server: server)
    let outputs = Outputs()
    let account = Mutex("u1")
    var client = server.client
    let trip = client.trip
    client.trip = { id throws(FixDayError) in
      account.withLock { $0 = "u2" }
      return try await trip(id)
    }
    let sut = controller(server, outputs, entitlements: await switchedOn, client: client, accountID: { account.withLock { $0 } })
    await sut.tap(.runningLate, host: host.host)
    #expect(server.fixes.count == 1)
    #expect(host.adopted.isEmpty && outputs.applied.isEmpty)
    #expect(sut.phase == .idle && outputs.answered.isEmpty)
  }

  /// Final review 3: the chips tell the screen when they took a link, so it is not applied again.
  @Test func followSaysWhenItTookALink() async {
    let server = FakeFixServer()
    let host = FakeHost(owned(), server: server)
    let viewer = FakeHost(shared(as: .viewer), server: server)
    let sut = controller(server, Outputs(), entitlements: await switchedOn)
    let rain = FixPreselect(reason: .raining, stopID: nil)
    #expect(!sut.follow(rain, host: viewer.host))  // no role yet: the link waits
    #expect(sut.follow(rain, host: host.host))
    #expect(!sut.follow(rain, host: host.host))
    #expect(!sut.follow(nil, host: host.host))
    #expect(sut.preselected == .raining)
  }
}
