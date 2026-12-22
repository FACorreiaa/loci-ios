import SwiftUI

/// The one search box: Send while idle, Stop while a search streams
/// (NATIVE_DESIGN: "The Stop button replaces Send while streaming").
/// Starting goes through `SearchSessionController`; when the server names the
/// session, `onStarted` gets the link to push.
struct SearchComposer: View {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  var placeholder = "Ask Lugarly: “3 days in Lisbon with kids”"
  /// Text another control puts in the box (a category chip); cleared once taken.
  var seed: Binding<String>?
  var cityName: String?
  var latitude: Double?
  var longitude: Double?
  var sessionId: String?
  /// Where a trip edit typed here is drawn when there is no session. With one, the results page draws it.
  var tripSurface: TripTurnSurface = .discover
  var useDefaultProfile = true
  /// `.muse` draws the field as the Muse chat composer (musePill fill, radius 24). Behaviour is the same.
  var style: Style = .standard
  /// Bump to put the cursor in the field (the Muse header's "New chat").
  var focusRequest = 0
  /// Told when the field gains or loses the cursor: the Muse header's "is listening".
  var onFocusChange: (Bool) -> Void = { _ in }
  /// Offered the text before it becomes a search; returning true takes it
  /// (a standing request goes to the standing-task card instead).
  var intercept: ((String) -> Bool)?
  let onStarted: (SessionLink) -> Void

  enum Style { case standard, muse }

  private let controller = SearchSessionController.shared
  @State private var text = ""
  @State private var awaitingStart = false
  @State private var error: String?
  @State private var needsProfile = false
  @State private var confirmReplace = false
  @State private var showProfiles = false
  @State private var dictation = DictationController()
  @State private var showStopBuilder = false
  @FocusState private var isFocused: Bool

  private var isStreaming: Bool { controller.state.isActive }
  private var isDictating: Bool { dictation.state != .idle }
  private var canSend: Bool { !isDictating && !text.trimmingCharacters(in: .whitespaces).isEmpty }
  private var fieldRadius: CGFloat { style == .muse ? LociTheme.Muse.bubbleRadius : LociTheme.cornerRadius }
  private var surface: TripTurnSurface { Self.surface(sessionId: sessionId, tripSurface: tripSurface) }
  /// A results page draws its turn in the transcript; a panel draws it above the field.
  private var showsTurn: Bool { sessionId == nil && TripTurnCards.turn(controller.tripTurn, for: surface) != nil }
  /// The panel sits in a bottom inset on the Ask Loci tab: past this a pick list and its proposals scroll,
  /// so the field stays on screen at the largest text sizes.
  private static let panelMaxHeight: CGFloat = 360

  /// `.results(sessionId:)` when the composer continues a session, else the host's own surface.
  nonisolated static func surface(sessionId: String?, tripSurface: TripTurnSurface) -> TripTurnSurface {
    sessionId.map { .results(sessionId: $0) } ?? tripSurface
  }

  /// The next value of `awaitingStart`, given the last thing that happened to the composer.
  /// `continued`: a tap on the cards sent a request (Search instead, Try again, a pick).
  nonisolated enum StartWait: Equatable, Sendable { case sent, continued, started, stoppedStreaming, failedToStart }

  /// Waiting from a send or a continued turn until the search's page is pushed. A turn that ends
  /// without a start (a handled edit) stops the wait, so a later, unrelated start pushes nothing.
  /// The last thing that happened decides alone.
  nonisolated static func awaitsStart(after change: StartWait) -> Bool {
    switch change {
    case .sent, .continued: true
    case .started, .stoppedStreaming, .failedToStart: false
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      if showsTurn { turnPanel }
      field
    }
    .onChange(of: focusRequest) { isFocused = true }
    .onChange(of: isFocused) { _, focused in onFocusChange(focused) }
    .onChange(of: seed?.wrappedValue) { _, value in
      guard let value, !value.isEmpty else { return }
      text = value
      seed?.wrappedValue = ""
    }
    .onChange(of: controller.startedLink) { _, link in
      guard awaitingStart, let link else { return }
      awaitingStart = Self.awaitsStart(after: .started)
      onStarted(link)
    }
    // A handled trip turn ends without a start: a later, unrelated one must not push a page.
    .onChange(of: controller.state.isActive) { _, active in
      if !active { awaitingStart = Self.awaitsStart(after: .stoppedStreaming) }
    }
    .confirmationDialog("A search is still running. Replace it?", isPresented: $confirmReplace, titleVisibility: .visible) {
      Button("Start the new search", role: .destructive) { start() }
    }
    .alert("Create a travel profile first", isPresented: $needsProfile) {
      Button("Not now", role: .cancel) {}
      Button("Create a profile") { showProfiles = true }
    } message: {
      Text("Searches use your default travel profile. Add one in Settings › Travel profiles.")
    }
    .sheet(isPresented: $showProfiles) { NavigationStack { TravelProfilesView() } }
    .onChange(of: isStreaming) { _, streaming in if streaming { dictation.cancel() } }
    .onDisappear { dictation.cancel() }
    .sheet(isPresented: $showStopBuilder) {
      StopBuilderSheet { stops, suggestOrder in start(stops: stops, suggestOrder: suggestOrder) }
    }
    .errorAlert($error)
  }

  private var field: some View {
    HStack(alignment: .bottom, spacing: 8) {
      if style == .standard, !isStreaming, !isDictating {
        Button("Several cities", systemImage: "point.topleft.down.to.point.bottomright.curvepath") { showStopBuilder = true }
          .labelStyle(.iconOnly).frame(width: LociTheme.minTapTarget, height: LociTheme.minTapTarget)
          .foregroundStyle(Color.lociForest)
      }
      TextField(placeholder, text: $text, axis: .vertical)
        .font(style == .muse ? .museBody : .lociBody())
        .lineLimit(1...4)
        .submitLabel(.send)
        .onSubmit(send)
        // A multi-line field takes Return as a new line, not a submit: a
        // Return typed at the end sends, as the key's "send" label says.
        .onChange(of: text) { old, new in
          guard new.hasSuffix("\n"), !old.hasSuffix("\n") else { return }
          text = String(new.dropLast())
          send()
        }
        .focused($isFocused)
        .disabled(isDictating)
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(
          style == .muse ? Color.musePill : Color.lociCard,
          in: RoundedRectangle(cornerRadius: fieldRadius, style: .continuous)
        )
        .overlay {
          RoundedRectangle(cornerRadius: fieldRadius, style: .continuous)
            .stroke(style == .muse ? Color.clear : Color.lociBorder)
        }

      if !isStreaming, !dictation.isUnavailable {
        micButton
      }

      if isStreaming, awaitingStart || controller.startedLink != nil {
        // White on lociCoralFill: 5.63:1 light / 4.73:1 dark (lociPaper on lociCoral was 3.28:1 light).
        Button("Stop", systemImage: "stop.fill") { controller.stop() }
          .labelStyle(.iconOnly).frame(width: LociTheme.minTapTarget, height: LociTheme.minTapTarget)
          .background(Color.lociCoralFill, in: Circle()).foregroundStyle(Color.white)
      } else {
        Button("Send", systemImage: "arrow.up") { send() }
          .labelStyle(.iconOnly).frame(width: LociTheme.minTapTarget, height: LociTheme.minTapTarget)
          .background(Color.lociForest, in: Circle()).foregroundStyle(Color.lociOnForest)
          .disabled(!canSend)
          // The fill sits outside the button's label, so the system does not dim it.
          .opacity(canSend ? 1 : 0.4)
      }
    }
  }

  /// The cards at their own height, scrolling only once they outgrow the panel.
  private var turnPanel: some View {
    ViewThatFits(in: .vertical) {
      cards
      ScrollView { cards }.scrollBounceBehavior(.basedOnSize)
    }
    .frame(maxHeight: Self.panelMaxHeight)
  }

  private var cards: some View {
    // Search instead, Try again or a pick: the request may start a search, whose page this composer pushes.
    TripTurnCards(surface: surface, onSearchStarted: { awaitingStart = Self.awaitsStart(after: .continued) })
  }

  @ViewBuilder private var micButton: some View {
    Button(action: dictate) {
      switch dictation.state {
      case .idle:
        Image(systemName: "mic")
      case .recording:
        Image(systemName: "mic.fill")
          .foregroundStyle(Color.lociCoral)
          .symbolEffect(.pulse, options: .repeating).symbolEffectsRemoved(reduceMotion)
      case .transcribing:
        ProgressView()
      }
    }
    .frame(width: LociTheme.minTapTarget, height: LociTheme.minTapTarget)
    .contentShape(Rectangle())
    .foregroundStyle(Color.lociForest)
    .disabled(dictation.state == .transcribing)
    .accessibilityLabel(micLabel)
  }

  private var micLabel: String {
    switch dictation.state {
    case .idle: "Dictate"
    case .recording: "Stop recording"
    case .transcribing: "Transcribing"
    }
  }

  /// First tap records; the task it starts ends with the transcript. A second
  /// tap only stops the recording, so it has nothing to add.
  private func dictate() {
    Task {
      if let transcript = await dictation.toggle() {
        text = appendTranscript(text, transcript)
      } else if let message = dictation.error {
        dictation.error = nil
        error = message
      }
    }
  }

  private func send() {
    guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return }
    if let intercept, intercept(text) {
      text = ""
      return
    }
    if isStreaming { confirmReplace = true } else { start() }
  }

  private func start(stops: [StopInput] = [], suggestOrder: Bool = false) {
    let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    let query = stops.count >= 2 && typed.isEmpty ? "trip" : text
    awaitingStart = Self.awaitsStart(after: .sent)
    Task {
      do {
        try await controller.start(
          query: query,
          cityName: cityName,
          latitude: latitude,
          longitude: longitude,
          sessionId: stops.count >= 2 ? nil : sessionId,
          useDefaultProfile: useDefaultProfile,
          stops: stops,
          suggestOrder: suggestOrder,
          surface: surface
        )
        // Again once started: an older search that ended while the profile loaded must not have cleared the wait.
        awaitingStart = Self.awaitsStart(after: .sent)
        text = ""
      } catch SearchSessionController.StartError.noDefaultProfile {
        awaitingStart = Self.awaitsStart(after: .failedToStart)
        needsProfile = true
      } catch {
        awaitingStart = Self.awaitsStart(after: .failedToStart)
        self.error = error.userMessage
      }
    }
  }
}
