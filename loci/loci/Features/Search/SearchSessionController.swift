import BackgroundTasks
import Connect
import Foundation
import LociConnectProto
import Observation
import SwiftProtobuf
import UIKit

/// The one running search, app-wide. Leaving the screen that started it does
/// not stop it; backgrounding the app keeps reading for as long as iOS allows,
/// then detaches (the server keeps generating) and reconciles later.
///
/// Lifecycle, mirroring web's streamingService + resume-live.ts:
/// start → StreamChat → events reduced into `state` → envelope saved after each
/// event → COMPLETE/ERROR → local notification unless the user is looking at it.
/// Detached → on return, StreamChat{sessionId, resumeToken} replays what was
/// missed; if that ends without COMPLETE, GetChatSession is polled with backoff.
@MainActor @Observable final class SearchSessionController {
  static let shared = SearchSessionController()
  static let reconcileTaskID = "com.fernandocorreia.loci.search-reconcile"
  /// How long a run may take before polling gives up: the run store's
  /// staleness window (runs.StaleAfter, 10 min). A single city is done well
  /// before; a multi-city trip can take up to nine minutes.
  static let generationDeadline: TimeInterval = 10 * 60

  enum StartError: LocalizedError {
    case noDefaultProfile

    var errorDescription: String? { "Create a travel profile first. Searches use your default profile." }
  }

  private(set) var state = SearchState()
  /// Set when the server names the session; the screen that started the search pushes its results.
  var startedLink: SessionLink?
  /// The session a results screen is showing. No notification for it while the app is active.
  var viewingSessionId: String?

  private var envelope: SearchEnvelope?
  /// The trip answer of the current or last request typed on a surface that can draw trip edits.
  private(set) var tripTurn: TripTurn?
  /// What a handled turn puts back: the finished page it was typed on, if this controller held it.
  private var prior: SearchState?
  /// The open request carried a resume token: its `complete` can never be a handled turn.
  private var openedWithToken = false
  /// The automatic re-sends the current request has had.
  private var tripRetries = TripRetries()
  /// The trip the current or last search is about, if any.
  var currentTripId: String? { envelope?.tripId }
  private var streamTask: Task<Void, Never>?
  /// Bumped for every reader `streamTask` holds. A replaced reader's late exit
  /// compares its own number and leaves the new search's handle alone.
  private var streamGeneration = 0
  private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
  private var isForeground = true

  /// Opens one `StreamChat` call. The live one is `ChatStreamClient`; tests script it.
  typealias EventStream = @Sendable (Loci_Chat_ChatRequest) -> AsyncThrowingStream<Loci_Chat_StreamEvent, Error>

  private let store: SearchStore
  private let events: EventStream
  private let notify: @Sendable (SessionLink, Bool, String) async -> Void
  private let readSession: @Sendable (String) async -> Loci_Chat_ChatSession?
  private let sleep: @Sendable (Duration) async -> Void
  private let capture: @MainActor (AnalyticsEvent, [String: Any]) -> Void
  private let now: @MainActor () -> Date
  private let primesPush: Bool
  private let applied: @MainActor (TripEditModel) async -> Void
  private let pushRegistered: @MainActor () -> Bool

  init(
    store: SearchStore = SearchStore(),
    events: @escaping EventStream = { ChatStreamClient().events($0) },
    notify: @escaping @Sendable (SessionLink, Bool, String) async -> Void = { await SearchNotifier().post(link: $0, succeeded: $1, query: $2) },
    session: @escaping @Sendable (String) async -> Loci_Chat_ChatSession? = SearchSessionController.liveSession,
    sleep: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) },
    capture: @escaping @MainActor (AnalyticsEvent, [String: Any]) -> Void = { Analytics.capture($0, $1) },
    now: @escaping @MainActor () -> Date = Date.init,
    primesPush: Bool = true,
    applied: @escaping @MainActor (TripEditModel) async -> Void = { await TripEditApplier.live.applied($0) },
    pushRegistered: @escaping @MainActor () -> Bool = { PushRegistration.shared.isRegistered }
  ) {
    self.store = store
    self.events = events
    self.notify = notify
    self.readSession = session
    self.sleep = sleep
    self.capture = capture
    self.now = now
    self.primesPush = primesPush
    self.applied = applied
    self.pushRegistered = pushRegistered
    self.envelope = store.loadEnvelope()
  }

  /// GetChatSession; nil on any failure.
  @Sendable static func liveSession(_ sessionId: String) async -> Loci_Chat_ChatSession? {
    let chat = Loci_Chat_ChatServiceClient(client: ConnectTransport.shared.protocolClient)
    var request = Loci_Chat_GetChatSessionRequest()
    request.sessionID = sessionId
    return try? await rpc("", request, { await chat.getChatSession(request: $0, headers: [:]) }).session
  }

  /// Returns when no reader runs and no re-send or poll is pending. For tests;
  /// never call it while a stream is held open.
  func waitUntilIdle() async {
    while let task = streamTask {
      await task.value
      if streamTask == task { streamTask = nil }
    }
  }

  // MARK: - Starting and stopping

  /// Start a search. Replaces any running one: one active search at a time.
  /// `sessionId` continues an existing conversation (web: follow-up messages).
  /// `useDefaultProfile` is false for Discover and Nearby, which web runs
  /// without a profile; the dashboard and chat need one.
  func start(
    query: String,
    cityName: String? = nil,
    latitude: Double? = nil,
    longitude: Double? = nil,
    profileId: String? = nil,
    sessionId: String? = nil,
    useDefaultProfile: Bool = true,
    stops: [StopInput] = [],
    suggestOrder: Bool = false,
    tripId: String? = nil,
    surface: TripTurnSurface? = nil
  ) async throws {
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }
    var profile = profileId
    if profile == nil, useDefaultProfile {
      profile = try await defaultProfileId()
      if profile == nil { throw StartError.noDefaultProfile }
    }

    // Read before `stop()`, which would mark a running search finished.
    prior = sessionId != nil && state.sessionId == sessionId && !state.isActive ? state : nil
    stop()
    // Not awaited: the search runs while the user reads why we'd like to notify them.
    if primesPush { Task { await PushPrimer.shared.primeIfNeeded() } }

    let envelope = SearchEnvelope(
      sessionId: sessionId,
      requestId: UUID().uuidString.lowercased(),
      profileId: profile,
      query: trimmed,
      cityName: cityName,
      latitude: latitude,
      longitude: longitude,
      startedAt: now(),
      finished: false,
      notified: false,
      stops: stops.count >= 2 ? stops : nil,
      suggestOrder: stops.count >= 2 ? suggestOrder : nil,
      tripId: tripId,
      surface: surface
    )
    self.envelope = envelope
    store.save(envelope)
    tripTurn = surface.map { TripTurn(requestId: envelope.requestId, text: trimmed, surface: $0) }
    tripRetries = TripRetries()

    var fresh = SearchState()
    fresh.query = trimmed
    fresh.cityName = cityName
    fresh.sessionId = sessionId
    fresh.status = .streaming
    state = fresh
    startedLink = nil
    open(Self.request(from: envelope, resuming: false))
  }

  /// The user tapped Stop. The server may finish anyway; nothing is notified.
  func stop() {
    streamTask?.cancel()
    streamTask = nil
    if state.isActive {
      tripTurn = Self.stoppedTurn(tripTurn, envelope: envelope)
      state = Self.stopped(state, prior: prior, keepsPage: Self.keepsPage(envelope))
    }
    if var envelope {
      envelope.finished = true
      envelope.notified = true
      self.envelope = envelope
    }
    store.clearEnvelope()
    endBackgroundTask()
  }

  // MARK: - Reading the stream

  private func open(_ request: Loci_Chat_ChatRequest) {
    openedWithToken = !request.resumeToken.isEmpty
    let events = events(request)
    let generation = nextStreamGeneration()
    streamTask = Task { [weak self] in
      do {
        for try await event in events {
          guard let self, !Task.isCancelled else { return }
          await self.receive(event)
        }
        // A cancelled stream ends without throwing. Stop, a replacing search or
        // the background expiring cancelled it; whichever it was handled the rest.
        guard !Task.isCancelled else { return }
        await self?.streamEnded(generation)
      } catch is CancellationError {
        // Stopped by the user or detached for the background; both handled by the caller.
      } catch {
        guard !Task.isCancelled else { return }
        await self?.streamFailed(error, generation)
      }
    }
  }

  private func nextStreamGeneration() -> Int {
    streamGeneration += 1
    return streamGeneration
  }

  /// Let go of `streamTask` only if it is still the reader `generation` numbered.
  private func releaseStream(_ generation: Int) {
    if generation == streamGeneration { streamTask = nil }
  }

  private func receive(_ event: Loci_Chat_StreamEvent) async {
    let edit = foldTripTurn(event)
    let effect = state.apply(event)
    if let current = envelope {
      var envelope = current
      envelope.sessionId = state.sessionId ?? envelope.sessionId
      envelope.lastEventId = state.lastEventId ?? envelope.lastEventId
      envelope.domain = state.domain ?? envelope.domain
      envelope.cityName = state.cityName ?? envelope.cityName
      if case .route = event.payload, let route = state.route { envelope.routeData = try? route.serializedData() }
      if current.surface != nil, let tripTurn { envelope.tripOnly = tripTurn.onlyTripEvents && tripTurn.received > 0 }
      // Most events (tokens without an id, progress) change nothing worth a disk write.
      if envelope != current {
        self.envelope = envelope
        store.save(envelope)
      }
    }
    switch effect {
    case .started(let link): startedLink = link
    case .completed where isHandledEnd(event):
      settleTurn()
    case .completed:
      // COMPLETE with load_from_session: the result is stored, not streamed (web fetches it too).
      if state.needsSessionFetch, let sessionId = state.sessionId { await fetchStoredResult(sessionId: sessionId) }
      // Replaced or stopped while fetching: this search is no longer the one in `state`.
      guard !Task.isCancelled else { return }
      await finish()
    case .failed(let message, _) where turnTakesFailure:
      failTurn(.failed(message.isEmpty ? "The search failed." : message))
    case .failed: await finish()
    case nil: break
    }
    // Last: the applier awaits a network read, and a `start()` during it must
    // not find an old event still waiting to be reduced into the new search.
    if let edit { await applied(edit) }
  }

  /// The stream closed cleanly. Without COMPLETE the server is still going
  /// (a resume replays only what was buffered), so poll for the stored result.
  /// `streamTask` stays set while polling, so a return to the foreground does
  /// not start a second reader for the same search.
  private func streamEnded(_ generation: Int) async {
    defer { releaseStream(generation) }
    guard state.isActive else { return }
    if await tripTurnRecoversDrop(generation) { return }
    state.status = .detached
    await pollUntilFinished()
  }

  private func streamFailed(_ error: Error, _ generation: Int) async {
    defer { releaseStream(generation) }
    if await tripTurnAbsorbs(error, generation) { return }
    // A dropped connection mid-search is not the search failing: the server keeps going.
    if case APIError.network = error, state.sessionId != nil {
      state.status = .detached
      await pollUntilFinished()
      return
    }
    state.status = .failed(error.userMessage)
    await finish()
  }

  private func finish() async {
    guard var envelope, !envelope.finished else { return }
    envelope.finished = true
    let isViewing = isForeground && viewingSessionId != nil && viewingSessionId == state.sessionId
    let plan = Self.finishPlan(
      handled: false,
      completed: state.status == .completed,
      hasResult: state.hasResult,
      isViewing: isViewing,
      notified: envelope.notified,
      isRegistered: pushRegistered(),
      hasLink: state.link != nil
    )
    // A partial result is still a result: web keeps it and shows the error on the rail.
    if plan.savesResult { store.saveResult(state) }
    // Metric: finished itinerary (web: chatStream.ts, on COMPLETE). Every
    // completion — streamed, resumed or polled — passes through here once.
    if plan.countsItinerary { capture(.itineraryFinished, ["city": state.cityName ?? ""]) }
    // Watching a search land is the moment a rating ask is earned.
    if plan.promptsReview { ReviewPrompter.shared.recordSuccess() }
    if plan.notifies, let link = state.link {
      envelope.notified = true
      await notify(link, state.status == .completed, state.query)
    }
    self.envelope = envelope
    store.clearEnvelope()
    endBackgroundTask()
  }

  // MARK: - Reattaching

  /// Replay what was missed, then poll if the replay does not reach COMPLETE.
  private func resume(_ envelope: SearchEnvelope) {
    if resumeTripTurn(envelope) { return }
    guard envelope.sessionId != nil else {
      // Never got as far as a session id: nothing on the server to find.
      state.status = .failed("The search was interrupted before it started. Try again.")
      store.clearEnvelope()
      return
    }
    if state.sessionId != envelope.sessionId { state = Self.placeholder(from: envelope) }
    state.status = .detached
    // Without a resume token the server would start the search again (and spend
    // quota), so only ask the stored session.
    guard envelope.lastEventId != nil else {
      let generation = nextStreamGeneration()
      streamTask = Task { [weak self] in
        await self?.pollUntilFinished()
        self?.releaseStream(generation)
      }
      return
    }
    open(Self.request(from: envelope, resuming: true))
  }

  private func pollUntilFinished() async {
    // A hotel report already here is the answer; GetChatSession has no copy to wait for.
    if state.settleDetachedReport() {
      await finish()
      return
    }
    guard let envelope, let sessionId = envelope.sessionId else { return }
    var delay: TimeInterval = 2
    while now().timeIntervalSince(envelope.startedAt) < Self.generationDeadline + 30 {
      if Task.isCancelled || !state.isActive { return }
      if await checkServer(sessionId: sessionId, since: envelope.startedAt) { return }
      await sleep(.seconds(delay))
      delay = min(delay * 2, 30)
    }
    state.status = .failed("This search didn't finish. Try it again.")
    await finish()
  }

  /// One GetChatSession. True when the session has a result saved after this
  /// search started (a follow-up reuses a session that already had one).
  /// `isNew` replaces the `updated_at` test where a touched session is not enough.
  @discardableResult private func checkServer(
    sessionId: String, since started: Date, isNew: ((Loci_Chat_ChatSession) -> Bool)? = nil
  ) async -> Bool {
    guard
      let session = await readSession(sessionId),
      session.hasCurrentItinerary, isNew?(session) ?? (session.updatedAt.date >= started.addingTimeInterval(-5)),
      // Stopped, or replaced by another search, while the call was out.
      !Task.isCancelled, state.sessionId == sessionId
    else { return false }
    if state.destination == .itinerary || !state.hasResult { state.adopt(session.currentItinerary) }
    state.status = .completed
    await finish()
    return true
  }

  /// GetChatSession for a result the stream announced but did not carry.
  private func fetchStoredResult(sessionId: String) async {
    guard let session = await readSession(sessionId), session.hasCurrentItinerary
    else { return }
    state.adopt(session.currentItinerary)
    state.needsSessionFetch = false
  }

  // MARK: - App lifecycle

  func sceneDidEnterBackground() {
    isForeground = false
    guard state.isActive, backgroundTask == .invalid else { return }
    // The handler runs on the main thread and must end the task before it
    // returns, or iOS kills the app; a hop through a Task would be too late.
    backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "loci-search") { [weak self] in
      MainActor.assumeIsolated { self?.backgroundTimeExpired() }
    }
  }

  func sceneDidBecomeActive() {
    isForeground = true
    endBackgroundTask()
    guard streamTask == nil, let envelope, !envelope.finished else { return }
    resume(envelope)
  }

  /// iOS is about to suspend the app: let go of the stream, keep the envelope,
  /// and ask for a background refresh to check on the search.
  /// Also the tests' stand-in for iOS suspending the app.
  func backgroundTimeExpired() {
    streamTask?.cancel()
    streamTask = nil
    if state.isActive { state.status = .detached }
    if let envelope { store.save(envelope) }
    Self.scheduleReconcile()
    endBackgroundTask()
  }

  private func endBackgroundTask() {
    guard backgroundTask != .invalid else { return }
    UIApplication.shared.endBackgroundTask(backgroundTask)
    backgroundTask = .invalid
  }

  // MARK: - Background refresh

  static func registerBackgroundTask() {
    // `.main`: the launch handler is main-actor isolated (the type is), so a
    // background queue would trip the isolation check at runtime.
    BGTaskScheduler.shared.register(forTaskWithIdentifier: reconcileTaskID, using: .main) { task in
      guard let task = task as? BGAppRefreshTask else { return }
      let work = Task { @MainActor in
        let done = await SearchSessionController.shared.reconcileInBackground()
        task.setTaskCompleted(success: done)
      }
      task.expirationHandler = { work.cancel() }
    }
  }

  static func scheduleReconcile() {
    let request = BGAppRefreshTaskRequest(identifier: reconcileTaskID)
    request.earliestBeginDate = Date(timeIntervalSinceNow: 60)
    try? BGTaskScheduler.shared.submit(request)
  }

  /// Called by the background refresh: one server check, then notify or reschedule.
  func reconcileInBackground() async -> Bool {
    guard let envelope = envelope ?? store.loadEnvelope(), !envelope.finished, !Self.waitsForForeground(envelope),
      let sessionId = envelope.sessionId
    else { return true }
    self.envelope = envelope
    if state.sessionId != sessionId { state = Self.placeholder(from: envelope) }
    state.status = .detached
    if state.settleDetachedReport() {
      await finish()
      return true
    }
    if await checkServer(sessionId: sessionId, since: envelope.startedAt) { return true }
    if now().timeIntervalSince(envelope.startedAt) > Self.generationDeadline + 60 {
      state.status = .failed("This search didn't finish. Try it again.")
      await finish()
      return true
    }
    Self.scheduleReconcile()
    return false
  }

  // MARK: - Opening a session

  /// The state to show for a session link: the live search, this phone's saved
  /// copy, or the server's (every domain since proto v5.22 stores the lists).
  /// A hotel comparison stores no result, only its thread: a link to one
  /// (`domain=chat`) that this phone did not run shows the verdict from there.
  func state(for link: SessionLink) async -> SearchState? {
    if state.sessionId == link.sessionId { return state }
    if let saved = store.loadResult(for: link) { return saved }
    guard let session = await readSession(link.sessionId) else { return nil }
    if session.hasCurrentItinerary {
      let restored = SearchState.restored(link: link, result: session.currentItinerary)
      if restored.hasResult { return restored }
    }
    guard link.domain == SessionLink.chatDomain else { return nil }
    return SearchState.restoredComparison(link: link, history: session.conversationHistory)
  }

  // MARK: - Helpers

  private func defaultProfileId() async throws -> String? {
    let profiles = Loci_Profile_ProfileServiceClient(client: ConnectTransport.shared.protocolClient)
    let response = try await rpc("Could not load your travel profiles.") {
      await profiles.getUserPreferenceProfiles(request: .init(), headers: [:])
    }
    return (response.profiles.first(where: \.isDefault) ?? response.profiles.first)?.id
  }

  static func placeholder(from envelope: SearchEnvelope) -> SearchState {
    var state = SearchState()
    state.sessionId = envelope.sessionId
    state.query = envelope.query
    state.cityName = envelope.cityName
    state.domain = envelope.domain
    state.destination = SearchDestination(domain: envelope.domain ?? "")
    state.lastEventId = envelope.lastEventId
    // A multi-city search resumes after its ROUTE; the envelope kept it, so
    // the cities' events land on their cities rather than on each other.
    if let data = envelope.routeData, let route = try? Loci_Chat_RoutePayload(serializedBytes: data) {
      state.restoreCities(route: route) { _ in nil }
      for i in state.stops.indices { state.stops[i].error = nil }
    }
    return state
  }

  /// The same ChatRequest fields web sends (chatStream.ts), plus the resume pair on a reattach.
  static func request(from envelope: SearchEnvelope, resuming: Bool) -> Loci_Chat_ChatRequest {
    var request = Loci_Chat_ChatRequest()
    request.message = envelope.query
    request.requestID = envelope.requestId
    if let sessionId = envelope.sessionId { request.sessionID = sessionId }
    if let cityName = envelope.cityName, !cityName.isEmpty { request.cityName = cityName }
    if let profileId = envelope.profileId { request.profileID = profileId }
    if let latitude = envelope.latitude, let longitude = envelope.longitude {
      request.userLocation.latitude = latitude
      request.userLocation.longitude = longitude
    }
    for stop in envelope.stops ?? [] {
      var input = Loci_Chat_TripStopInput()
      input.cityName = stop.cityName
      if let nights = stop.nights { input.nights = Int32(nights) }
      request.stops.append(input)
    }
    request.suggestOrder = envelope.suggestOrder ?? false
    if resuming, let token = envelope.lastEventId { request.resumeToken = token }
    if let tripId = envelope.tripId, !tripId.isEmpty { request.tripID = tripId }
    // Sent on every request, resumes included: without it the server answers
    // pasted hotel links with something an older build can draw.
    request.capabilities = envelope.surface != nil ? [.hotelComparison, .tripEdit] : [.hotelComparison]
    if envelope.intent == "search" { request.intent = .search }
    return request
  }
}

// MARK: - Trip turn

extension SearchSessionController {
  /// What `finish()` does at the end of a request.
  nonisolated struct FinishPlan: Equatable, Sendable {
    var savesResult, countsItinerary, promptsReview, notifies: Bool
  }

  /// The surface of the current or last request.
  var currentSurface: TripTurnSurface? { envelope?.surface }

  /// A trip turn typed on a results page runs and is still a trip turn: the page keeps what it showed.
  var holdsPage: Bool { state.isActive && Self.keepsPage(envelope) }
  /// What that page showed, if this controller held it; nil for a page restored from disk.
  var heldPage: SearchState? { prior }

  /// The four things `finish()` may do. A handled trip turn does none: its card
  /// is the answer, and the page it was typed on is left as it was.
  /// Once this phone is registered for APNs the server announces the run
  /// itself, killed app included; a local notification would be a second banner.
  nonisolated static func finishPlan(
    handled: Bool,
    completed: Bool,
    hasResult: Bool,
    isViewing: Bool,
    notified: Bool,
    isRegistered: Bool,
    hasLink: Bool
  ) -> FinishPlan {
    guard !handled else { return FinishPlan(savesResult: false, countsItinerary: false, promptsReview: false, notifies: false) }
    return FinishPlan(
      savesResult: completed || hasResult,
      countsItinerary: completed,
      promptsReview: completed && isViewing,
      notifies: !notified && !isViewing && !isRegistered && hasLink
    )
  }

  /// "Search instead": the same message as a search, under a new id. The edit card stays.
  /// Synchronous and guarded, so a second tap sends nothing (ruling 5). False when it was a no-op.
  @discardableResult func searchInstead() -> Bool {
    guard !state.isActive, var turn = tripTurn, !turn.searchedInstead, var envelope else { return false }
    let requestId = UUID().uuidString.lowercased()
    turn.searchedInstead = true
    turn.begin(requestId: requestId)
    tripTurn = turn
    envelope.requestId = requestId
    envelope.intent = "search"
    envelope.tripId = nil
    continueTurn(envelope)
    return true
  }

  /// The traveller answered "Which trip do you mean?": the same message again, about that trip.
  func pick(tripID: String) {
    guard !state.isActive, var turn = tripTurn, turn.pickedTripID == nil, var envelope else { return }
    let requestId = UUID().uuidString.lowercased()
    turn.pickedTripID = tripID
    turn.begin(requestId: requestId)
    tripTurn = turn
    envelope.requestId = requestId
    envelope.tripId = tripID
    // An edit, never a search: after Search instead the envelope still says "search", which is charged.
    envelope.intent = nil
    continueTurn(envelope)
  }

  /// "Try again" on a notice: the same request, with the same id, intent and trip (web P2).
  func retry() {
    guard !state.isActive, var turn = tripTurn, let envelope else { return }
    switch turn.notice {
    case .inFlight, .dropped, .failed: break
    case .editLimit, .searchLimit, nil: return
    }
    turn.begin(requestId: envelope.requestId)
    // Re-sending a pick holds its rows again: a tap on another would be a second edit under this key.
    if let tripId = envelope.tripId, turn.pick.contains(where: { $0.tripID == tripId }) { turn.pickedTripID = tripId }
    tripTurn = turn
    continueTurn(envelope)
  }

  /// Folds the event into the turn. Returns the edit to hand the applier, once the event is reduced.
  private func foldTripTurn(_ event: Loci_Chat_StreamEvent) -> TripEditModel? {
    guard envelope?.surface != nil, var turn = tripTurn else { return nil }
    turn.fold(event)
    tripTurn = turn
    guard case .tripEdit = event.payload, let edit = turn.edit, edit.state == .applied else { return nil }
    return edit
  }

  /// A `complete` that ends a turn answered only with trip events. Never one on a
  /// resumed request, nor one whose result is stored rather than streamed (ruling 9).
  private func isHandledEnd(_ event: Loci_Chat_StreamEvent) -> Bool {
    guard envelope?.surface != nil, let tripTurn, !openedWithToken, tripTurn.onlyTripEvents,
      case .complete(let complete) = event.payload
    else { return false }
    return !complete.loadFromSession
  }

  /// Nothing but trip events came, and cards show or the turn keeps a results page: a failure is the turn's notice.
  private var turnTakesFailure: Bool {
    guard envelope?.surface != nil, let tripTurn, tripTurn.onlyTripEvents else { return false }
    return tripTurn.hasCards || Self.keepsPage(envelope)
  }

  /// A failure under cards: a notice, never `.failed` on the search state, whose
  /// rail would offer "Run the search again", a charged search without the capability.
  private func failTurn(_ notice: TripTurn.Notice) {
    guard var turn = tripTurn else { return }
    turn.notice = notice
    // A failed pick frees the rows (ruling 6), unless it already applied an edit:
    // another row would then be a second edit under the same key and Undo.
    if let picked = turn.pickedTripID, envelope?.tripId == picked, turn.edit?.state != .applied { turn.pickedTripID = nil }
    tripTurn = turn
    settleTurn()
  }

  /// The handled end: the page the turn was typed on comes back, and nothing a
  /// search does at its end runs. The envelope stays in memory for a continuation.
  private func settleTurn() {
    state = prior ?? SearchState()
    if var envelope {
      envelope.finished = true
      self.envelope = envelope
    }
    store.clearEnvelope()
    endBackgroundTask()
  }

  /// Opens a continuation from the in-memory envelope: nothing to await, so a second tap finds it busy.
  private func continueTurn(_ next: SearchEnvelope) {
    var envelope = next
    // A foreground resume decides from the stored envelope, and this request has had no event yet.
    envelope.tripOnly = nil
    envelope.lastEventId = nil
    // The handled end left it finished and off disk; this request is a run of its own.
    envelope.finished = false
    envelope.notified = false
    envelope.startedAt = now()
    self.envelope = envelope
    store.save(envelope)
    tripRetries = TripRetries()
    // The last request's reader may still be closing; its late end must not detach this one.
    streamTask?.cancel()
    streamTask = nil
    showStreaming(envelope)
    startedLink = nil
    open(Self.request(from: envelope, resuming: false))
  }
}

// MARK: - Trip recovery

extension SearchSessionController {
  /// `Aborted` ("still working on your last message"): the wait before each re-send, then the notice (ruling 7).
  nonisolated static let inFlightWaits: [Duration] = [.seconds(2), .seconds(4), .seconds(8)]
  /// A drop after only trip events: the wait before each re-send, then the cards are the answer (rulings 2, 10).
  nonisolated static let resendWaits: [Duration] = [.seconds(2), .seconds(4)]

  /// Automatic re-sends of one request. Only a new request or Try again starts from none.
  struct TripRetries {
    var inFlight = 0
    var resent = 0
  }

  /// What a capable request does when its stream ends without an answer.
  private nonisolated enum TripRecovery {
    /// Only trip events so far: the same request again, same id, no resume token. A resume could charge a search.
    case resend
    /// Nothing yet, in a session: one free session read, then Try again (owner decision, 2026-12-04).
    case readSessionOnce
    /// Nothing yet, no session: Try again. Never re-sent: a search would be charged twice (ruling 7).
    case tryAgain
    /// A search event came: today's detach, poll or resume (ruling 2).
    case today
  }

  /// Read from `envelope.tripOnly`, which `receive` keeps as `onlyTripEvents && received > 0`
  /// for this request's own events (never `hasCards`), and which survives a relaunch.
  private nonisolated static func recovery(for envelope: SearchEnvelope) -> TripRecovery {
    guard envelope.surface != nil else { return .today }
    switch envelope.tripOnly {
    case true?: return .resend
    case false?: return .today
    case nil:
      guard envelope.sessionId != nil else { return .tryAgain }
      // Search instead is a search: charged before its first event and still running after a drop,
      // so today's free poll finds it, where Try again would charge it twice.
      return envelope.intent == "search" ? .today : .readSessionOnce
    }
  }

  /// A trip turn waits for the foreground, which re-sends it or offers Try again.
  /// In the background a session read could only finish it as a search.
  nonisolated static func waitsForForeground(_ envelope: SearchEnvelope) -> Bool {
    recovery(for: envelope) != .today
  }

  /// A thrown error on a capable request, before today's handling. True when the turn took it.
  private func tripTurnAbsorbs(_ error: Error, _ generation: Int) async -> Bool {
    guard let envelope, envelope.surface != nil else { return false }
    let settled = envelope.finished && !state.isActive
    // Typed first, even once settled: an error event and then the edit limit is the edit limit.
    // After a search event it is that search's failure, and a re-sent search is charged twice.
    if let typed = error as? TripStreamError, tripTurn != nil, envelope.tripOnly != false {
      await recover(from: typed, settled: settled, generation)
      return true
    }
    // Already settled (or finished): a late throw must not mark the page put back as failed.
    if settled { return true }
    // The search quota: a results page with no card yet shows it on its rail, with the plans. Elsewhere nothing
    // draws a failed search, so it is the turn's limit notice, with the plans and no Try again.
    if let limit = error as? SearchLimitError {
      guard Self.limitIsTheTurns(envelope, turn: tripTurn) else { return false }
      failTurn(.searchLimit(limit.message))
      return true
    }
    if case APIError.network = error { return await tripTurnRecoversDrop(generation) }
    guard turnTakesFailure else { return false }
    failTurn(.failed(error.userMessage))
    return true
  }

  private func recover(from error: TripStreamError, settled: Bool, _ generation: Int) async {
    switch error {
    case .editLimit(let message):
      endTurn(notice: .editLimit(message))
    case .inFlight(let message):
      // Once the turn has ended nothing is re-sent; the notice offers Try again.
      guard !settled, tripRetries.inFlight < Self.inFlightWaits.count else {
        endTurn(notice: .inFlight(message))
        return
      }
      let wait = Self.inFlightWaits[tripRetries.inFlight]
      tripRetries.inFlight += 1
      await resend(after: wait, generation)
    }
  }

  /// A drop, or a stream that closed without `complete`. True when the turn took it.
  private func tripTurnRecoversDrop(_ generation: Int) async -> Bool {
    guard let envelope, tripTurn != nil else { return false }
    switch Self.recovery(for: envelope) {
    case .today:
      return false
    case .resend:
      guard tripRetries.resent < Self.resendWaits.count else {
        // Still dropping: the cards shown are the answer, with no notice.
        endTurn(notice: nil)
        return true
      }
      let wait = Self.resendWaits[tripRetries.resent]
      tripRetries.resent += 1
      await resend(after: wait, generation)
    case .readSessionOnce, .tryAgain:
      await endBeforeAnyEvent(generation)
    }
    return true
  }

  /// The same request again, from the in-memory envelope: same id, no resume token. The turn's
  /// count of events is kept, since it is the same request, and the envelope was never settled.
  private func resend(after wait: Duration, _ generation: Int) async {
    await sleep(wait)
    // Stopped, replaced or suspended while waiting: whichever it was handled the rest.
    guard isCurrent(generation), state.isActive, let envelope else { return }
    open(Self.request(from: envelope, resuming: false))
  }

  /// Nothing of this request came. In a session, one free read first: it finishes the search if the
  /// session has a result newer than the start. Otherwise Try again. Never re-sent.
  private func endBeforeAnyEvent(_ generation: Int) async {
    if let envelope, let sessionId = envelope.sessionId {
      let held = prior?.itinerary
      let started = envelope.startedAt
      if await checkServer(sessionId: sessionId, since: started, isNew: { Self.answersSince(started, $0, held: held) }) { return }
      // False also when stopped or replaced during the read: that run is not this one to settle.
      guard isCurrent(generation) else { return }
    }
    endTurn(notice: .dropped(TripEditCopy.dropped))
  }

  /// Back in the foreground with a capable request that had only trip events, or none yet. Runs
  /// before today's `sessionId == nil` guard: an edit typed on Discover has no session. False for today's resume.
  private func resumeTripTurn(_ envelope: SearchEnvelope) -> Bool {
    guard let surface = envelope.surface, Self.waitsForForeground(envelope) else { return false }
    if tripTurn == nil {
      // Relaunched: rebuilt from the envelope. A re-send's replay fills it.
      var turn = TripTurn(requestId: envelope.requestId, text: envelope.query, surface: surface)
      turn.searchedInstead = envelope.intent == "search"
      tripTurn = turn
    }
    if Self.recovery(for: envelope) == .resend {
      // Never automatically past the deadline: after the server's 48-hour edit log a re-send is routed
      // afresh, applied again and charged. Cards on screen are the answer; with none, Try again, same id.
      if now().timeIntervalSince(envelope.startedAt) > Self.generationDeadline {
        endTurn(notice: tripTurn?.hasCards == true ? nil : .dropped(TripEditCopy.dropped))
        return true
      }
      // Never the stored token: it is a trip event's, and a resume can charge a search (Review Focus 1).
      showStreaming(envelope)
      open(Self.request(from: envelope, resuming: false))
      return true
    }
    if let sessionId = envelope.sessionId, state.sessionId != sessionId { state = Self.placeholder(from: envelope) }
    state.status = .detached
    let generation = nextStreamGeneration()
    streamTask = Task { [weak self] in
      await self?.endBeforeAnyEvent(generation)
      self?.releaseStream(generation)
    }
    return true
  }

  /// A result of this request's own: a reply posted at or after the start (no slack), or an itinerary
  /// other than the one the page held. `updated_at` is not enough: watch runs, confirmed cards,
  /// EndSession and other devices move it. With no itinerary held, only the reply counts.
  nonisolated static func answersSince(_ started: Date, _ session: Loci_Chat_ChatSession, held: Loci_Chat_AiCityResponse?) -> Bool {
    let replied = session.conversationHistory.contains {
      $0.role == .assistant && $0.origin != .proactive && $0.timestamp.date >= started
    }
    return replied || held.map { $0 != session.currentItinerary } == true
  }

  /// Settles the turn showing `notice`, or none.
  private func endTurn(notice: TripTurn.Notice?) {
    if var turn = tripTurn {
      turn.notice = notice
      tripTurn = turn
    }
    settleTurn()
  }

  /// A fresh streaming state for this request, as `start` shows one. `prior` stays for the handled end.
  private func showStreaming(_ envelope: SearchEnvelope) {
    var fresh = SearchState()
    fresh.query = envelope.query
    fresh.cityName = envelope.cityName
    fresh.sessionId = envelope.sessionId
    fresh.status = .streaming
    state = fresh
  }

  /// Still the reader numbered `generation`, and not cancelled.
  private func isCurrent(_ generation: Int) -> Bool { !Task.isCancelled && generation == streamGeneration }
}
