import LociConnectProto
import StoreKit
import SwiftUI

/// The result page for one search session: web's `/itinerary`, `/hotels`,
/// `/restaurants` and `/activities` with `?sessionId=&cityName=&domain=`.
///
/// While the search runs it shows skeleton cards, then the places as the
/// structured events land; tokens are never rendered (web does the same). Opened later (a notification tap, a deep link)
/// it restores the session the way web's `restoreOrHydrateSession` does:
/// the live search, then this phone's copy, then GetChatSession, then a re-run.
///
/// Once the trip behind a finished itinerary has loaded, the page is that
/// trip's live day and the answer is its Overview (`ResultsDay`).
///
/// Drawn as a Muse chat (apps/_reviews/muse-chat-contract.md): the query is the
/// user bubble, the answer and its places are the agent bubble.
struct SearchResultsView: View {
  let link: SessionLink
  /// The prompt a Recents row carried. When the session cannot be restored,
  /// "Run it again" starts it afresh (web re-runs from `?message=`).
  var rerunMessage: String?

  @Environment(\.dismiss) private var dismiss
  @Environment(\.requestReview) private var requestReview
  private let controller = SearchSessionController.shared
  private let reviews = ReviewPrompter.shared
  private let router = AppRouter.shared
  @State private var restored: SearchState?
  @State private var exportError: String?
  @State private var isRestoring = false
  @State private var saveStatus: String?
  @State private var error: String?
  @State private var isComposing = false
  @State private var flash: MuseActivity.Flash?
  /// Proactive messages and the standing-task card, after the search turn.
  @State private var thread = MuseThread()
  @State private var scroll = ScrollPosition()
  /// A message a chat push named, to bring into view once it is on the page.
  @State private var revealMessageId: String?
  /// A re-run started from this page and not yet named by the server.
  @State private var awaitingRerun = false
  /// The session a re-run started; the page follows it from then on.
  @State private var followedSessionId: String?
  /// The live day of the trip behind the answer.
  @State private var day: ResultsDay
  /// This page is the one in front, whichever of its sides shows.
  @State private var isOnScreen = false
  /// A push brought the traveller here for a message in the thread.
  @State private var cameForMessage = false

  /// Design previews hand in the answer and the day behind it.
  init(link: SessionLink, rerunMessage: String? = nil, restored: SearchState? = nil, day: ResultsDay? = nil) {
    self.link = link
    self.rerunMessage = rerunMessage
    _restored = State(initialValue: restored)
    _day = State(initialValue: day ?? ResultsDay())
  }

  /// The session this page shows: the link's, or the one a re-run started.
  private var sessionId: String { followedSessionId ?? link.sessionId }

  /// The re-run between Start and the server naming its session.
  private var isRerunPending: Bool { awaitingRerun && controller.state.sessionId == nil && controller.state.status != .idle }

  /// The live search when it is this session, otherwise what was restored. While a trip turn typed
  /// here runs as a trip turn, the page it was typed on.
  private var state: SearchState? {
    Self.shownState(
      live: controller.state,
      sessionId: sessionId,
      holdsPage: controller.holdsPage,
      heldPage: controller.heldPage,
      restored: restored,
      isRerunPending: isRerunPending
    )
  }

  /// This page is showing the search that is streaming right now. Read from the controller, not from
  /// `state`, which is the held page while a trip turn runs: the Stop bar must stay.
  private var isLive: Bool {
    controller.state.isActive && (controller.state.sessionId == sessionId || isRerunPending)
  }

  /// What the header and the flash read: the running request while one is live, else the page.
  private var activityState: SearchState? { isLive ? controller.state : state }

  /// The page, or the held one while a trip turn runs, then what was restored, then the live state
  /// if neither was kept: never nil on a live page, whose "Search not found" re-runs (and charges) it.
  nonisolated static func shownState(
    live: SearchState,
    sessionId: String,
    holdsPage: Bool,
    heldPage: SearchState?,
    restored: SearchState?,
    isRerunPending: Bool
  ) -> SearchState? {
    if holdsPage, live.sessionId == sessionId { return heldPage ?? restored ?? live }
    return live.sessionId == sessionId || isRerunPending ? live : restored
  }

  /// A page with a trip card stays on the answer, as does one held while its trip turn runs.
  /// Any follow-up typed here makes a turn, so a turn alone is not enough: one answered as a
  /// search ("plan me 3 days") opens its new itinerary on its Day.
  nonisolated static func keepsAnswer(turn: TripTurn?, holdsPage: Bool, sessionId: String) -> Bool {
    let page = TripTurnSurface.results(sessionId: sessionId)
    return TripTurnCards.turn(turn, for: page) != nil || holdsPage && turn?.surface == page
  }

  /// The status the flash reads. A follow-up the cards answered puts the page back as it was,
  /// which reads as a finished search: nothing was found, so nothing is celebrated.
  nonisolated static func flashStatus(_ status: SearchState.Status?, turn: TripTurn?, sessionId: String) -> SearchState.Status? {
    guard status == .completed, let turn, turn.surface == .results(sessionId: sessionId), turn.onlyTripEvents else { return status }
    return nil
  }

  /// The scroll id of this page's trip turn, in the transcript.
  static let turnAnchor = "results-trip-turn"

  /// What the page scrolls to its trip turn on: the turn's in-flight bubble, then its answer.
  nonisolated struct TurnScroll: Equatable, Sendable {
    let requestId: String
    let isAnswer: Bool
    let notice: TripTurn.Notice?
  }

  /// The follow-up box sits under a long itinerary, and the turn lands at the top of the transcript.
  /// A new key when this page's turn first shows its in-flight bubble, then its answer (edit, pick,
  /// notice, "That's already been handled."), then a new notice: each scrolls to the turn once.
  nonisolated static func turnScroll(_ turn: TripTurn?, holdsPage: Bool, sessionId: String) -> TurnScroll? {
    let page = TripTurnSurface.results(sessionId: sessionId)
    if let shown = TripTurnCards.turn(turn, for: page) {
      return TurnScroll(requestId: shown.requestId, isAnswer: true, notice: shown.notice)
    }
    guard let running = TripTurnCards.inFlight(turn, for: page, holdsPage: holdsPage) else { return nil }
    return TurnScroll(requestId: running.requestId, isAnswer: false, notice: nil)
  }

  private var showsDay: Bool { day.screen(state) == .day }

  var body: some View {
    sides
      .navigationTitle(link.destination.title)
      .errorAlert($exportError)
      .errorAlert($error)
      .museFlash(
        $flash,
        status: Self.flashStatus(activityState?.status, turn: controller.tripTurn, sessionId: sessionId),
        places: activityState?.places.count ?? 0
      )
      .task(id: reviews.isPromptDue) { await askForReviewIfDue() }
      .task(id: sessionId) {
        await restoreIfNeeded()
        guard !sessionId.isEmpty else { return }
        await thread.loadHistory(sessionId: sessionId)
        // Opened from a chat push (cold or warm start): the message is loaded now.
        if let refresh = router.takeThreadRefresh(for: sessionId) { await reveal(refresh) }
      }
      .task(id: ResultsDay.key(state)) {
        await day.load(state) {
          // A trip card typed here, or the page held while its turn runs, keeps the page on the answer.
          isComposing || thread.card != nil || revealMessageId != nil || cameForMessage
            || Self.keepsAnswer(turn: controller.tripTurn, holdsPage: controller.holdsPage, sessionId: sessionId)
        }
      }
      // A handled turn leaves `ResultsDay.key` as it was, so the day's trip is read again here.
      .onChange(of: AskLociController.shared.changes) { Task { await day.trip?.store?.reload() } }
      // A chat push for this page while it is on screen, or a tap on one that
      // re-selects it: fetch the thread again so the new message appears.
      .onChange(of: router.threadRefresh) { _, refresh in
        guard refresh?.sessionId == sessionId, isOnScreen, let refresh = router.takeThreadRefresh(for: sessionId) else { return }
        Task {
          await thread.loadHistory(sessionId: sessionId)
          await reveal(refresh)
        }
      }
      // A re-run from "Search not found": follow the session the server names.
      .onChange(of: controller.startedLink) { _, started in
        guard awaitingRerun, let started else { return }
        awaitingRerun = false
        followedSessionId = started.sessionId
        noteViewing()
      }
      .onAppear {
        isOnScreen = true
        noteViewing()
      }
      .onChange(of: showsDay) { noteViewing() }
      .onDisappear {
        isOnScreen = false
        if controller.viewingSessionId == sessionId { controller.viewingSessionId = nil }
      }
  }

  /// The Day shows none of the thread, so a message for it gets its banner.
  private func noteViewing() {
    guard isOnScreen else { return }
    if !showsDay {
      controller.viewingSessionId = sessionId
    } else if controller.viewingSessionId == sessionId {
      controller.viewingSessionId = nil
    }
  }

  @ViewBuilder private var sides: some View {
    if showsDay, let store = day.trip?.store {
      LiveDayView(store: store, location: day.environment.location) { show(.overview) }
        .toolbar { ToolbarItem(placement: .principal) { daySwitch } }
    } else {
      answer
    }
  }

  @ViewBuilder private var daySwitch: some View {
    if let trip = day.trip { TripTabPicker(model: trip) { show($0) } }
  }

  private func show(_ tab: TripScreenModel.Tab) { Task { await day.show(tab) } }

  private var answer: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 12) {
        if let state {
          SearchTranscript(state: state, caption: caption) { query in Task { await rerun(query) } }
          actions(state)
          MuseThreadTail(thread: thread, sessionId: state.sessionId ?? sessionId)
        } else if isRestoring || awaitingRerun {
          SkeletonCards().padding(.top, 12)
        } else {
          unavailable
        }
      }
      .padding(.horizontal, LociTheme.defaultPadding)
      .padding(.vertical, 12)
    }
    .scrollPosition($scroll)
    .onChange(of: revealMessageId) { _, id in
      guard let id else { return }
      withAnimation(LociTheme.resultArrive) { scroll.scrollTo(id: id, anchor: .top) }
      revealMessageId = nil
    }
    // A follow-up's trip turn lands above the answer, far from the box it was typed in.
    .onChange(of: Self.turnScroll(controller.tripTurn, holdsPage: controller.holdsPage, sessionId: sessionId)) { _, key in
      guard key != nil else { return }
      withAnimation(LociTheme.resultArrive) { scroll.scrollTo(id: Self.turnAnchor, anchor: .top) }
    }
    // A card or a confirmation lands under a long answer: bring it into view.
    .onChange(of: thread.card != nil) { _, hasCard in if hasCard { scrollToEnd() } }
    .onChange(of: thread.confirmedWatchId) { _, id in if id != nil { scrollToEnd() } }
    .background(Color.museCanvas.ignoresSafeArea())
    .safeAreaInset(edge: .top, spacing: 0) {
      VStack(spacing: 0) {
        MuseChatHeader(
          activity: .resolve(activityState, flash: flash, isListening: isComposing),
          leadingSystemImage: "chevron.left",
          leadingLabel: "Back",
          onLeading: { dismiss() },
          onNewChat: newChat
        )
        if day.screen(state) == .overview {
          daySwitch.padding(.bottom, 8).frame(maxWidth: .infinity).background(Color.museCanvas)
        }
      }
    }
    .safeAreaInset(edge: .bottom, spacing: 0) { bottomBar }
    // With the trip named, Ask Loci proposes changes to it ("add a coffee
    // stop on day 2") rather than answering in general.
    .askLociContext(
      AskLociScreen(
        screen: "results_\(link.destination.rawValue)",
        city: state?.cityName ?? link.cityName,
        trips: [state?.savedTripID].compactMap { $0 }
      )
    )
    .toolbarVisibility(.hidden, for: .navigationBar)
    .interactivePopEnabled()
  }

  /// Ask for a rating once the finished-search flash has settled. Leaving the
  /// page first drops the ask; the count stands, so the next success earns it again.
  private func askForReviewIfDue() async {
    guard reviews.isPromptDue else { return }
    try? await Task.sleep(for: ReviewPrompter.settleDelay)
    guard !Task.isCancelled else {
      reviews.skipPrompt()
      return
    }
    guard reviews.isPromptDue else { return }
    reviews.didPrompt()
    requestReview()
  }

  // MARK: - Pieces

  /// The city above the answer, and the place count once it has finished.
  /// Progress lives in the header's status line.
  private var caption: String? {
    let count = state.flatMap { state in
      !state.isActive && !state.places.isEmpty
        ? String(AttributedString(localized: "^[\(state.places.count) place](inflect: true)").characters) : nil
    }
    let parts = [state?.cityName ?? link.cityName, count].compactMap { $0 }.filter { !$0.isEmpty }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
  }

  /// Save and Share, which lived in the navigation bar before the Muse header replaced it.
  @ViewBuilder private func actions(_ state: SearchState) -> some View {
    let canSave = !isLive && state.hasPlaceResult
    if canSave || state.hasPlaceResult {
      // Up to four pills: side by side, stacked at accessibility text sizes.
      AdaptiveStack(spacing: 8) {
        if canSave {
          Button(saveStatus ?? "Save", systemImage: saveStatus == nil ? "bookmark" : "bookmark.fill") { Task { await save(state) } }
            .disabled(saveStatus != nil)
        }
        if state.hasPlaceResult, let source = FlightSource(rawValue: state.destination.rawValue),
          let city = state.cityData?.city ?? state.cityName ?? link.cityName, !city.isEmpty
        {
          FindFlightsButton(
            source: source,
            city: city,
            latitude: state.cityData?.centerLatitude,
            longitude: state.cityData?.centerLongitude
          )
        }
        if state.hasPlaceResult {
          ShareLink(item: ShareText.build(title: shareTitle(state), groups: state.dayGroups, description: state.cityData?.description_p)) {
            Label("Share", systemImage: "square.and.arrow.up")
          }
          // The itinerary page's PDF lives in Trip Kit (with its day gate).
          if state.destination != .itinerary {
            ResultsExportButton(
              destination: state.destination,
              stops: state.dayGroups.flatMap(\.stops),
              title: shareTitle(state),
              cityName: state.cityData?.city ?? state.cityName ?? "",
              error: $exportError
            )
          }
        }
      }
      .buttonStyle(MusePillButtonStyle())
      .padding(.leading, 4)
      .sensoryFeedback(.success, trigger: saveStatus)
    }
  }

  /// Stop while this search streams; the follow-up composer once it has finished.
  @ViewBuilder private var bottomBar: some View {
    if isLive {
      Button("Stop", systemImage: "stop.fill") { controller.stop() }
        .buttonStyle(MusePillButtonStyle())
        .frame(maxWidth: .infinity)
        .padding(LociTheme.defaultPadding)
        .background(Color.museCanvas)
    } else if let state, !state.isActive, state.sessionId != nil {
      // Follow-ups continue this session (web /chat sends sessionId + cityName),
      // so the page keeps showing the live state under the same link.
      SearchComposer(
        placeholder: "Ask a follow-up",
        cityName: state.cityName,
        sessionId: state.sessionId,
        style: .muse,
        onFocusChange: { isComposing = $0 },
        intercept: offerStandingTask
      ) { _ in }
        .padding(.horizontal, LociTheme.defaultPadding)
        .padding(.vertical, 10)
        .background(Color.museCanvas)
    }
  }

  private var unavailable: some View {
    LociEmptyState(
      title: "Search not found",
      message: "This search finished on another device or has expired.",
      mascot: .searching
    ) {
      if let message = rerunMessage, !message.isEmpty {
        Button("Run it again") { Task { await runAgain(message) } }
          .lociProminentButton()
      }
    }
  }

  // MARK: - Actions

  /// "New chat": leave this page for Ask Loci with the cursor in its composer,
  /// from whichever tab pushed it (Discover, Saved or Ask Loci itself).
  private func newChat() {
    dismiss()
    router.startNewChat()
  }

  private func scrollToEnd() {
    withAnimation(LociTheme.resultArrive) { scroll.scrollTo(edge: .bottom) }
  }

  /// Bring the pushed message into view; without an id this thread knows, the
  /// newest message is at the end.
  private func reveal(_ refresh: ThreadRefresh) async {
    // The message is in the answer's thread, not on the day.
    cameForMessage = true
    await day.show(.overview)
    if let id = refresh.messageId.flatMap(thread.messageId(matching:)) {
      revealMessageId = id
    } else if !thread.messages.isEmpty {
      scrollToEnd()
    }
  }

  /// A follow-up that reads like "every morning, tell me…" becomes a
  /// standing-task card on this thread instead of a new search.
  private func offerStandingTask(_ text: String) -> Bool {
    guard StandingRequest.matches(text) else { return false }
    Task { await thread.offer(text) }
    return true
  }

  private func restoreIfNeeded() async {
    // A Recents row whose prompt kept no session has nothing to restore.
    guard controller.state.sessionId != sessionId, restored == nil, !sessionId.isEmpty else { return }
    isRestoring = true
    restored = await controller.state(for: link)
    isRestoring = false
  }

  private func rerun(_ query: String) async {
    do {
      try await controller.start(query: query, cityName: state?.cityName ?? link.cityName)
    } catch { self.error = error.userMessage }
  }

  /// Start the row's prompt again as a new search; the page follows it once
  /// the server names the session (`startedLink`).
  private func runAgain(_ message: String) async {
    awaitingRerun = true
    do {
      try await controller.start(query: message, cityName: link.cityName)
    } catch {
      awaitingRerun = false
      self.error = error.userMessage
    }
  }

  private func shareTitle(_ state: SearchState) -> String {
    let city = state.cityData?.city ?? state.cityName ?? ""
    let name = state.itinerary?.itineraryResponse.itineraryName ?? ""
    return name.isEmpty ? state.destination.bookmarkTitle(city: city) : name
  }

  /// Web's Save: the phone already keeps its copy when the search finishes;
  /// this adds the account bookmark with the fields /itinerary sends.
  private func save(_ state: SearchState) async {
    let city = state.cityData?.city ?? state.cityName ?? ""
    let description = state.cityData.map { $0.description_p.isEmpty ? "Itinerary for \(city)" : $0.description_p } ?? "Itinerary for \(city)"
    do {
      try await ResultsAPI.bookmark(title: shareTitle(state), description: description, cityName: city, sessionId: state.sessionId)
      saveStatus = "Saved"
    } catch { self.error = error.userMessage }
  }
}

/// One search as a chat turn: the query as the user bubble, then everything
/// the server sent back inside a single agent bubble. Pure rendering of a
/// `SearchState`, so the design preview can show it without a session.
struct SearchTranscript: View {
  let state: SearchState
  var caption: String?
  var onRerun: (String) -> Void = { _ in }

  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private var hasAgentTurn: Bool { state.status != .idle || state.hasResult }
  private var arrival: AnyTransition { reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity) }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      if !state.query.isEmpty {
        MuseBubble(role: .user) { Text(state.query) }
      }
      // A trip turn typed on this page, live or restored from disk: its typed words as a bubble of
      // their own, then its cards, above the answer they changed.
      if let sessionId = state.sessionId {
        TripTurnCards(surface: .results(sessionId: sessionId), pageQuery: state.query).id(SearchResultsView.turnAnchor)
      }
      if let caption {
        Text(caption).lociCoordStyle().padding(.horizontal, 4).padding(.top, 4)
      }
      if hasAgentTurn {
        MuseBubble(role: .agent) { MultiCityResults(state: state, onRerun: onRerun) }.transition(arrival)
      }
    }
    .animation(reduceMotion ? LociTheme.reducedFade : LociTheme.resultArrive, value: hasAgentTurn)
  }
}

extension SearchDestination {
  var title: String {
    switch self {
    case .itinerary: "Itinerary"
    case .hotels: "Hotels"
    case .restaurants: "Restaurants"
    case .activities: "Activities"
    }
  }
}

/// Placeholder cards while the first results are on their way.
struct SkeletonCards: View {
  var body: some View {
    VStack(spacing: 12) {
      ForEach(0..<3, id: \.self) { _ in
        RoundedRectangle(cornerRadius: LociTheme.cornerRadius).fill(Color.lociMuted).frame(height: 96)
      }
    }
    .redacted(reason: .placeholder)
    .accessibilityElement()
    .accessibilityLabel("Loading results")
  }
}
