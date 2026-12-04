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

  init(
    store: SearchStore = SearchStore(),
    events: @escaping EventStream = { ChatStreamClient().events($0) },
    notify: @escaping @Sendable (SessionLink, Bool, String) async -> Void = { await SearchNotifier().post(link: $0, succeeded: $1, query: $2) },
    session: @escaping @Sendable (String) async -> Loci_Chat_ChatSession? = SearchSessionController.liveSession,
    sleep: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) },
    capture: @escaping @MainActor (AnalyticsEvent, [String: Any]) -> Void = { Analytics.capture($0, $1) },
    now: @escaping @MainActor () -> Date = Date.init,
    primesPush: Bool = true
  ) {
    self.store = store
    self.events = events
    self.notify = notify
    self.readSession = session
    self.sleep = sleep
    self.capture = capture
    self.now = now
    self.primesPush = primesPush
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
    tripId: String? = nil
  ) async throws {
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }
    var profile = profileId
    if profile == nil, useDefaultProfile {
      profile = try await defaultProfileId()
      if profile == nil { throw StartError.noDefaultProfile }
    }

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
      tripId: tripId
    )
    self.envelope = envelope
    store.save(envelope)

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
    if state.isActive { state.status = state.hasResult ? .completed : .failed(SearchState.stoppedMessage) }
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
    let effect = state.apply(event)
    if let current = envelope {
      var envelope = current
      envelope.sessionId = state.sessionId ?? envelope.sessionId
      envelope.lastEventId = state.lastEventId ?? envelope.lastEventId
      envelope.domain = state.domain ?? envelope.domain
      envelope.cityName = state.cityName ?? envelope.cityName
      if case .route = event.payload, let route = state.route { envelope.routeData = try? route.serializedData() }
      // Most events (tokens without an id, progress) change nothing worth a disk write.
      if envelope != current {
        self.envelope = envelope
        store.save(envelope)
      }
    }
    switch effect {
    case .started(let link): startedLink = link
    case .completed:
      // COMPLETE with load_from_session: the result is stored, not streamed (web fetches it too).
      if state.needsSessionFetch, let sessionId = state.sessionId { await fetchStoredResult(sessionId: sessionId) }
      // Replaced or stopped while fetching: this search is no longer the one in `state`.
      guard !Task.isCancelled else { return }
      await finish()
    case .failed: await finish()
    case nil: break
    }
  }

  /// The stream closed cleanly. Without COMPLETE the server is still going
  /// (a resume replays only what was buffered), so poll for the stored result.
  /// `streamTask` stays set while polling, so a return to the foreground does
  /// not start a second reader for the same search.
  private func streamEnded(_ generation: Int) async {
    defer { releaseStream(generation) }
    guard state.isActive else { return }
    state.status = .detached
    await pollUntilFinished()
  }

  private func streamFailed(_ error: Error, _ generation: Int) async {
    defer { releaseStream(generation) }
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
    // A partial result is still a result: web keeps it and shows the error on the rail.
    if state.status == .completed || state.hasResult { store.saveResult(state) }
    // Metric: finished itinerary (web: chatStream.ts, on COMPLETE). Every
    // completion — streamed, resumed or polled — passes through here once.
    if state.status == .completed { capture(.itineraryFinished, ["city": state.cityName ?? ""]) }
    let isViewing = isForeground && viewingSessionId != nil && viewingSessionId == state.sessionId
    // Watching a search land is the moment a rating ask is earned.
    if state.status == .completed, isViewing { ReviewPrompter.shared.recordSuccess() }
    // Once this phone is registered for APNs the server announces the run
    // itself, killed app included; a local notification would be a second banner.
    if !envelope.notified, !isViewing, !PushRegistration.shared.isRegistered, let link = state.link {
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
  @discardableResult private func checkServer(sessionId: String, since started: Date) async -> Bool {
    guard
      let session = await readSession(sessionId),
      session.hasCurrentItinerary, session.updatedAt.date >= started.addingTimeInterval(-5),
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
    guard let envelope = envelope ?? store.loadEnvelope(), !envelope.finished, let sessionId = envelope.sessionId else { return true }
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
