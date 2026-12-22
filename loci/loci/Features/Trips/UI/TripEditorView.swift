import Connect
import LociConnectProto
import SwiftProtobuf
import SwiftUI

/// The trip page (web: /trips/:id). Every edit is one TripService RPC that
/// returns the new TripDraft, whose `version` is the next `baseVersion`, so a
/// stale edit from another device is refused by the server rather than merged;
/// the refusal raises "This trip changed on another device" and a reload.
///
/// The page is split into its web components: `TripHero`,
/// `TripPreferencesSection`, the days, `TripExportSection` and
/// `TripChecklistsSection`. The trip is read cache-through (`LocalCache`,
/// kind `.trip`): the phone's copy draws at once, GetTrip replaces it, and a
/// copy the server could not confirm is shown read-only with the cache chip.
struct TripEditorView: View {
  let tripID: String

  @State private var trip: Loci_Trip_TripDraft?

  @State private var driveCost: DriveCostModel?
  @State private var loaded: Loaded<Loci_Trip_TripDraft>?
  @State private var isEditing = false
  @State private var renaming: Loci_Trip_TripStop?
  @State private var isRenaming = false
  @State private var renameText = ""
  @State private var picking: PickerTarget?
  @State private var error: String?
  @State private var hasConflict = false
  @State private var side = ResultsSideData()
  @State private var checklist: TripChecklistStore
  @State private var editQueue: Task<Void, Never>?
  /// The day being walked stop by stop (pushed as WalkDayView).
  @State private var walkingDay: WalkDay?
  @State private var planning = false
  /// How to get around from each stay; read-only, so every role sees it.
  @State private var transport = StayTransportModel()
  /// A shared trip's open suggestions; empty on a trip planned alone.
  @State private var proposals: [Loci_Chat_ActionProposal] = []
  @State private var lookedAgainForFix = false
  /// A shared trip's comments, and the stop the composer is about ("" for the trip).
  @State private var comments: [Loci_Trip_TripComment] = []
  @State private var commentsHasMore = false
  @State private var commentAbout = ""
  /// A trip brief's `?swap=<stop>`: the stop to open the swap picker on, once.
  @State private var swapStopID: String?
  /// Trip tracking: rename, history, delete, a stop's note and removing a day.
  @State private var isRenamingTrip = false
  /// What was typed in a sheet whose save failed; the sheet comes back with it once the alert is gone.
  @State private var renameDraft: String?
  @State private var pendingDraft: PendingDraft?
  @State private var isShowingHistory = false
  @State private var isConfirmingDelete = false
  @State private var noting: TripEditorTrackingPresentations.NoteTarget?
  @State private var removingDay: Loci_Trip_TripDay?
  /// The AI edit (its version) this appearance has scrolled to.
  @State private var scrolledToEdit: Int64?
  @Environment(\.dismiss) private var dismiss
  private let tripActions: TripActionService = ConnectTripActionService()

  /// Design previews pass a trip and a checklist and never touch the network.
  private let isOffline: Bool
  private let expandsPreferences: Bool
  /// Every trip the server returns here, for the Day beside this page.
  private let onTrip: (Loci_Trip_TripDraft) -> Void
  /// The Day beside this page: its ticks, and the walk's. Nil in previews.
  private let live: TripOverviewLive?

  init(
    tripID: String,
    trip: Loci_Trip_TripDraft? = nil,
    checklist: TripChecklistStore? = nil,
    isOffline: Bool = false,
    expandsPreferences: Bool = false,
    swapStopID: String? = nil,
    live: TripOverviewLive? = nil,
    onTrip: @escaping (Loci_Trip_TripDraft) -> Void = { _ in }
  ) {
    self.onTrip = onTrip
    self.live = live
    _swapStopID = State(initialValue: swapStopID)
    self.tripID = tripID
    self.isOffline = isOffline
    self.expandsPreferences = expandsPreferences
    _trip = State(initialValue: trip)
    _checklist = State(initialValue: checklist ?? TripChecklistStore(tripID: tripID))
  }

  var body: some View {
    Group {
      if let trip {
        ScrollViewReader { proxy in
          List {
            Section {
              TripHero(trip: trip)
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            }
            if let live { TripProgressHeader(live: live, isOwner: isOwner) }
            togetherSections(trip)
            if isOwner {
              Section {
                NavigationLink(value: AppRoute.tripJournal(id: tripID)) {
                  Label {
                    VStack(alignment: .leading, spacing: 2) {
                      Text("Journal").font(.lociHeadline())
                      Text("Your notes and photos, day by day.")
                        .font(.lociCaption()).foregroundStyle(Color.lociMutedInk)
                    }
                  } icon: {
                    Image(systemName: "book").foregroundStyle(Color.lociCoral)
                  }
                }
              }
            }
            if RecapRules.tripHasEnded(trip) {
              Section {
                NavigationLink(value: AppRoute.tripRecap(id: tripID)) {
                  Label {
                    VStack(alignment: .leading, spacing: 2) {
                      Text("Your trip recap").font(.lociHeadline())
                      Text("The places, the kilometres and what Lugarly learned about your taste.")
                        .font(.lociCaption()).foregroundStyle(Color.lociMutedInk)
                    }
                  } icon: {
                    Image(systemName: "sparkles").foregroundStyle(Color.lociCoral)
                  }
                }
              }
            }
            if let loaded, loaded.staleSince != nil {
              Section {
                CacheChip(loaded: loaded)
                if !canEdit { Text("Connect to edit").lociCoordStyle(10) }
              }
              .listRowBackground(Color.clear)
            }
            TripPreferencesSection(constraints: trip.constraints, startsExpanded: expandsPreferences) { setPreference($0) }
              .disabled(!canEdit)
            TripPlanSection(
              trip: trip,
              onSetDates: { start, end in enqueue { await setDates(start, end) } },
              onSetStay: { stay in enqueue { await setStay(stay) } },
              onAddFlight: { flight in enqueue { await addFlight(flight) } },
              onRemoveFlight: { id in enqueue { await removeFlight(id) } }
            )
              .disabled(!canEdit)
            StayTransportSections(trip: trip, model: transport)
            if let live { SeenBeforeLine(live: live, isOwner: isOwner, isOnline: isConfirmed) }
            ForEach(trip.days, id: \.id) { day in daySection(day, trip: trip) }
            if isEditing, canEditDays(trip) {
              Section { Button("Add day", systemImage: "plus") { enqueue { handle(await actions.addDay()) } } }
            }
            if trip.hasStopChecks { CheckSourceNote() }
            if !trip.legs.isEmpty { legsSection(trip.legs) }
            TripExportSection(trip: trip, isPro: side.isPro)
            // Packing and expenses are the owner's own lists.
            if isOwner { TripChecklistsSection(store: checklist) }
          }
          // Again whenever a stay, or the stop a day begins at, changes.
          .task(id: StayTransportModel.key(trip)) { if !isOffline { await transport.load(trip) } }
          .readsTripProgress(live, isOwner: isOwner)
          // The first stop an AI edit touched, once per appearance and edit.
          .onChange(of: editScrollKey, initial: true) { scrollToEdit(proxy) }
        }
      } else {
        ProgressView()
      }
    }
    .settingsStyle(trip?.title ?? "Trip")
    .environment(\.editMode, .constant(isEditing ? .active : .inactive))
    .onChange(of: canChange) { _, ok in if !ok { isEditing = false } }
    .toolbar {
      ToolbarItem(placement: .primaryAction) {
        Button(isEditing ? "Done" : (isOwner ? "Edit" : "Suggest")) { isEditing.toggle() }.disabled(!canChange)
      }
      if let trip, !isOffline, isOwner {
        ToolbarItem(placement: .secondaryAction) { TripShareMenu(trip: trip).id(trip.id) }
      }
      if let trip, !isOffline, canTrack(trip) {
        ToolbarItem(placement: .secondaryAction) {
          Button("Rename", systemImage: "pencil") {
            renameDraft = nil
            isRenamingTrip = true
          }
        }
        ToolbarItem(placement: .secondaryAction) {
          Button("History", systemImage: "clock.arrow.circlepath") { isShowingHistory = true }
        }
        ToolbarItem(placement: .secondaryAction) {
          Button("Delete trip", systemImage: "trash", role: .destructive) { isConfirmingDelete = true }
        }
      }
      // A co-planner's asks become suggestions for the owner.
      if canChange, !isOffline {
        ToolbarItem(placement: .primaryAction) {
          Button { planning = true } label: { Label("Ask the planner", systemImage: "bubble.left.and.text.bubble.right") }
        }
      }
    }
    .sheet(isPresented: $planning) {
      if let trip {
        TripPlannerSheet(
          trip: trip,
          currentVersion: { self.trip?.version },
          onTripChanged: { next in Task { await adopt(next) } },
          onReloadTrip: { await reload() }
        )
      }
    }
    .tripEditorTrackingPresentations(
      TripEditorTrackingPresentations(
        trip: trip,
        isRenaming: $isRenamingTrip,
        renameDraft: renameDraft,
        isShowingHistory: $isShowingHistory,
        isConfirmingDelete: $isConfirmingDelete,
        noting: $noting,
        removingDay: $removingDay,
        onRename: { title in enqueue { handle(await actions.rename(to: title), draft: .rename(title)) } },
        onRestored: { next in Task { await adopt(next, touchesLists: true) } },
        onNote: { stopID, note in enqueue { handle(await actions.setNote(stopID: stopID, note: note), draft: .note(stopID, note)) } },
        onRemoveDay: { day in enqueue { handle(await actions.removeDay(dayID: day.id)) } },
        onDelete: { enqueue { handle(await actions.delete { dismiss() }) } }
      )
    )
    .alert("Rename stop", isPresented: $isRenaming, presenting: renaming) { stop in
      TextField("Name", text: $renameText)
      Button("Cancel", role: .cancel) {}
      Button("Save") { enqueue { await rename(stop, to: renameText) } }
    }
    .alert("This trip changed on another device", isPresented: $hasConflict) {
      Button("Reload") { Task { await reload() } }
    } message: {
      Text("Your last change wasn't saved. Reload to see the latest version, then try again.")
    }
    .navigationDestination(item: $walkingDay) { WalkDayView(day: $0, ticks: live?.ticks($0)) }
    .sheet(item: $picking) { target in
      PlacePicker(cityName: trip?.cityName ?? "") { poi in
        enqueue {
          switch target {
          case .add(let dayID): await add(poi, toDay: dayID)
          case .replace(let stopID): await replace(stopID, with: poi)
          }
        }
      }
    }
    .errorAlert($error)
    .onChange(of: hasConflict) { presentPendingDraft() }
    .onChange(of: error) { presentPendingDraft() }
    .errorAlert($checklist.error)
    .task { await load() }
    .askLociContext(AskLociScreen(screen: "trip_detail", trips: [tripID]))
    // A card confirmed in Ask Loci, over this page.
    .onChange(of: AskLociController.shared.changes) { Task { await reload() } }
    // The first edit after an AI edit ends its rings.
    .onChange(of: trip?.version, initial: true) { _, version in
      if let version { highlights.clearIfEdited(tripID: tripID, shownVersion: version) }
    }
  }

  // MARK: - Sections

  /// Planning together: who is on the trip, their suggestions and their comments.
  @ViewBuilder
  private func togetherSections(_ trip: Loci_Trip_TripDraft) -> some View {
    if !isOffline {
      TripMembersSection(trip: trip, isOwner: isOwner) { dismiss() }
    }
    if !proposals.isEmpty {
      TripProposalsSection(
        proposals: proposals,
        isOwner: isOwner,
        showsReactions: isShared(trip),
        mayApply: mayApply,
        currentUserID: AuthSessionManager.shared.currentUserID,
        canApply: isConfirmed,
        onApply: { await applyProposal($0) },
        onDismiss: { await dismissProposal($0) },
        onReact: { await react($0, $1) }
      )
    }
    if !isOffline, isShared(trip) {
      TripCommentsSection(
        comments: comments,
        hasMore: commentsHasMore,
        stops: trip.days.flatMap(\.stops),
        aboutStopID: $commentAbout,
        onPost: { await postComment($0, stopID: $1) },
        onDelete: { await deleteComment($0) },
        onReport: { await reportComment($0, reason: $1) },
        onBlock: { await blockAuthor($0) },
        onLoadOlder: { await loadOlderComments() }
      )
    }
  }

  private func daySection(_ day: Loci_Trip_TripDay, trip: Loci_Trip_TripDraft) -> some View {
    Section {
      if let start = transport.dayStart(for: day) { DayStartRow(start: start, source: "trip") }
      ForEach(day.stops, id: \.id) { stop in
        // Retiming stays the owner's; a co-planner's edits become suggestions.
        StopRow(
          stop: stop,
          color: LociTheme.dayColor(Int(day.dayNumber)),
          isEditing: isEditing && canEdit,
          dayDate: day.checkDate,
          highlight: highlights.kind(tripID: tripID, stopID: stop.id),
          progressNote: live?.note(for: stop, isOwner: isOwner)
        ) { minutes in
          enqueue { await setDuration(stop, minutes: minutes) }
        }
        .moveDisabled(!canChange)
        .swipeActions(edge: .trailing) {
          if canChange {
            Button(isOwner ? "Remove" : "Suggest removing", role: .destructive) { enqueue { await remove(stop) } }
            Button(isOwner ? "Replace" : "Suggest a swap") { picking = .replace(stopID: stop.id) }.tint(.lociCoralFill)
          }
        }
        .swipeActions(edge: .leading) {
          if canTrack(trip) {
            Button("Note") { noting = .init(stop: stop) }.tint(.lociCoral)
          }
          if canEdit {
            Button("Rename") {
              renameText = stop.name
              renaming = stop
              isRenaming = true
            }.tint(.lociForest)
          }
        }
      }
      .onMove { from, to in
        guard isOwner else {
          // The row snaps back: the move waits for the owner to apply it.
          guard let index = from.first else { return }
          let change = SuggestedChange.move(
            stopID: day.stops[index].id,
            toDayID: day.id,
            toIndex: SuggestedChange.moveIndex(from: index, toOffset: to)
          )
          Task { await suggest(change) }
          return
        }
        var ids = day.stops.map(\.id)
        ids.move(fromOffsets: from, toOffset: to)
        enqueue { await reorder(day, ids: ids) }
      }
      if isEditing {
        Button(isOwner ? "Add a place to day \(day.dayNumber)" : "Suggest a place for day \(day.dayNumber)", systemImage: "plus") {
          picking = .add(dayID: day.id)
        }
      }
    } header: {
      VStack(alignment: .leading, spacing: 6) {
        HStack {
          Circle().fill(LociTheme.dayColor(Int(day.dayNumber))).frame(width: 10, height: 10)
          Text(day.cityName.isEmpty || day.cityName == trip.cityName ? "Day \(day.dayNumber)" : "Day \(day.dayNumber) · \(day.cityName)")
          if let checks = DayCheckTally(stops: day.stops, dayDate: day.checkDate).label {
            Text(checks).font(.lociCoord(10)).textCase(.uppercase).tracking(1.2).foregroundStyle(Color.lociHolo)
          }
          let walkDay = WalkDay.from(trip: trip, day: day)
          Button("Walk", systemImage: "figure.walk") { walkingDay = walkDay }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .disabled(walkDay.stops.isEmpty)
            .accessibilityLabel("Walk day \(day.dayNumber)")
          if isEditing, canEditDays(trip) {
            Button("Remove day", systemImage: "minus.circle") { removingDay = day }
              .labelStyle(.iconOnly)
              .buttonStyle(.borderless)
              .disabled(!TripEditorGate.canRemoveDay(trip: trip))
              .accessibilityLabel("Remove day \(day.dayNumber)")
          }
          if let date = DayTimeline.localMidnight(of: day) { Spacer(); Text(date, style: .date) }
        }
        TripDayHeaderToday(
          trip: trip,
          day: day,
          isOffline: isOffline,
          onFixed: { if $0.id == tripID { await adopt($0) } },
          current: { self.trip ?? trip },
          beforeFlush: { await editQueue?.value }
        )
      }
    }
  }

  private func legsSection(_ legs: [Loci_Trip_TripLeg]) -> some View {
    Section("Travel between cities") {
      ForEach(legs, id: \.id) { leg in
        VStack(alignment: .leading, spacing: 2) {
          Text("\(leg.fromName) → \(leg.toName)")
          Text("\(leg.mode) · \(Int(leg.distanceKm)) km · \(leg.durationMins / 60)h \(leg.durationMins % 60)m · after day \(leg.afterDay)").lociCoordStyle(10)
        }
      }
      if let driveCost { DriveCostRow(model: driveCost) }
    }
    .task(id: DriveCostModel.totalKm(legs)) { await loadDriveCost(km: DriveCostModel.totalKm(legs)) }
  }

  /// web: TripMoney — every leg's km summed; zero or a failure hides the line.
  private func loadDriveCost(km: Double) async {
    guard km > 0, !ResultsSideData.isOffline else { driveCost = nil; return }
    guard let estimate = try? await LocalContextAPI.driveCost(km: km) else { return }
    driveCost = DriveCostModel(estimate)
  }

  // MARK: - Loading

  /// The phone's copy first, then the server, the plan and the checklists
  /// together. Offline keeps the copy, read-only.
  private func load() async {
    guard !isOffline else { return }
    async let plan: Void = side.loadPlan()
    await reload()
    openSwapFromBrief()
    async let notes: Void = loadComments()
    await loadProposals()
    _ = await notes
    // A member's GetTripChecklist is NotFound; only the owner has lists.
    if isOwner { await checklist.load() }
    _ = await plan
  }

  /// Edits need the server; a copy the server has not confirmed is read-only.
  /// Only the owner edits; a co-planner suggests, a viewer reads.
  private var canEdit: Bool { isOwner && isConfirmed }

  /// A co-planner's adds, swaps, moves and removals go to the owner as suggestions.
  private var canSuggest: Bool { trip?.viewerRole == .coPlanner && isConfirmed }

  private var canChange: Bool { canEdit || canSuggest }

  private var isConfirmed: Bool {
    switch loaded {
    case .fresh, nil: true
    case .stale, .missing: false
    }
  }

  /// The server sets `owner` only when someone else reads the trip: here, a member.
  private var isOwner: Bool { !(trip?.hasOwner ?? false) }

  // MARK: - Edits

  /// Run an edit and adopt the trip the server returns; a stale `baseVersion`
  /// raises the conflict alert instead of a generic error.
  private func apply<Input: Sendable>(
    _ fallback: String,
    _ request: Input,
    _ call: @escaping @Sendable (Input) async -> ResponseMessage<Loci_Trip_TripDraft>
  ) async {
    do {
      let next = try await TripAPI.call(fallback, request, call)
      await adopt(next)
    } catch {
      if error.isVersionConflict {
        hasConflict = true
      } else if !error.isCancelled {
        self.error = error.message
      }
    }
  }

  /// Preference edits run one after another: each needs the `version` the
  /// previous one returned, or the second would be refused as a conflict.
  private func setPreference(_ patch: PreferencePatch) {
    enqueue { await sendPreference(patch) }
  }

  /// Every edit that sends `baseVersion` runs one after another on the same
  /// queue: two quick edits would otherwise both send the version before
  /// either landed, and the second would be refused as a change from another
  /// device.
  private func enqueue(_ edit: @escaping @MainActor () async -> Void) {
    let previous = editQueue
    editQueue = Task {
      await previous?.value
      await edit()
    }
  }

  private func sendPreference(_ patch: PreferencePatch) async {
    guard let trip else { return }
    var request = Loci_Trip_SetConstraintRequest()
    request.tripID = trip.id
    request.constraints = TripFormat.merged(trip.constraints, with: patch)
    request.baseVersion = trip.version
    guard request.constraints != trip.constraints else { return }
    await apply("Could not save the trip preferences.", request) { await TripAPI.client.setConstraint(request: $0, headers: [:]) }
  }

  private func reorder(_ day: Loci_Trip_TripDay, ids: [String]) async {
    guard let trip else { return }
    var request = Loci_Trip_ReorderStopsRequest()
    request.tripID = trip.id
    request.dayID = day.id
    request.orderedStopIds = ids
    request.baseVersion = trip.version
    await apply("Could not reorder.", request) { await TripAPI.client.reorderStops(request: $0, headers: [:]) }
  }

  private func rename(_ stop: Loci_Trip_TripStop, to name: String) async {
    guard let trip, !name.trimmingCharacters(in: .whitespaces).isEmpty else { return }
    var request = Loci_Trip_RenameStopRequest()
    request.tripID = trip.id
    request.stopID = stop.id
    request.name = name
    request.baseVersion = trip.version
    await apply("Could not rename the stop.", request) { await TripAPI.client.renameStop(request: $0, headers: [:]) }
  }

  private func setDuration(_ stop: Loci_Trip_TripStop, minutes: Int) async {
    guard let trip else { return }
    var request = Loci_Trip_EditStopDurationRequest()
    request.tripID = trip.id
    request.stopID = stop.id
    request.durationMinutes = Int32(minutes)
    if stop.hasStartMinute { request.startMinute = stop.startMinute }
    request.baseVersion = trip.version
    await apply("Could not change the duration.", request) { await TripAPI.client.editStopDuration(request: $0, headers: [:]) }
  }

  /// web: routes/trips/[id].tsx addStop
  private func add(_ poi: Loci_Poi_POIDetailedInfo, toDay dayID: String) async {
    guard let trip, let day = trip.days.first(where: { $0.id == dayID }) else { return }
    guard isOwner else {
      await suggest(.add(dayID: dayID, stop: Self.stop(from: poi, orderIndex: day.stops.count)))
      return
    }
    var request = Loci_Trip_AddStopRequest()
    request.tripID = trip.id
    request.dayID = dayID
    request.stop = Self.stop(from: poi, orderIndex: day.stops.count)
    request.baseVersion = trip.version
    await apply("Could not add the place.", request) { await TripAPI.client.addStop(request: $0, headers: [:]) }
  }

  private func replace(_ stopID: String, with poi: Loci_Poi_POIDetailedInfo) async {
    guard let trip, let old = trip.days.flatMap(\.stops).first(where: { $0.id == stopID }) else { return }
    guard isOwner else {
      await suggest(.replace(stopID: stopID, with: Self.stop(from: poi, orderIndex: Int(old.orderIndex))))
      return
    }
    var request = Loci_Trip_ReplaceStopRequest()
    request.tripID = trip.id
    request.stopID = stopID
    request.replacement = Self.stop(from: poi, orderIndex: Int(old.orderIndex))
    request.baseVersion = trip.version
    await apply("Could not replace the place.", request) { await TripAPI.client.replaceStop(request: $0, headers: [:]) }
  }

  static func stop(from poi: Loci_Poi_POIDetailedInfo, orderIndex: Int) -> Loci_Trip_TripStop {
    var stop = Loci_Trip_TripStop()
    stop.id = UUID().uuidString.lowercased()
    stop.poiID = poi.id
    stop.orderIndex = Int32(orderIndex)
    stop.name = poi.name
    let description = poi.descriptionPoi.isEmpty ? poi.description_p : poi.descriptionPoi
    stop.notes = description.isEmpty ? "Added from place search" : description
    return stop
  }

  private func remove(_ stop: Loci_Trip_TripStop) async {
    guard let trip else { return }
    guard isOwner else {
      await suggest(.remove(stopID: stop.id))
      return
    }
    var request = Loci_Trip_RemoveStopRequest()
    request.tripID = trip.id
    request.stopID = stop.id
    request.baseVersion = trip.version
    await apply("Could not remove the stop.", request) { await TripAPI.client.removeStop(request: $0, headers: [:]) }
  }
}

extension TripEditorView {
  private var highlights: TripEditHighlights { .shared }

  /// The first stop an AI edit touched and that edit's version, once the trip
  /// on screen has the stop; nil when there is nothing to scroll to.
  private var editScrollKey: String? {
    guard let trip, let version = highlights.version(tripID), let stopID = highlights.first(tripID),
      trip.days.contains(where: { $0.stops.contains { $0.id == stopID } })
    else { return nil }
    return "\(version)|\(stopID)"
  }

  /// Once per appearance and edit: the edit's first stop comes into view.
  private func scrollToEdit(_ proxy: ScrollViewProxy) {
    guard let version = highlights.version(tripID), scrolledToEdit != version, let stopID = highlights.first(tripID), editScrollKey != nil
    else { return }
    scrolledToEdit = version
    // After this frame, so the list has laid out the row.
    Task { withAnimation(LociTheme.resultArrive) { proxy.scrollTo(stopID, anchor: .center) } }
  }

  /// The new trip-tracking controls: owner-only, confirmed, on a server that has them.
  private func canTrack(_ trip: Loci_Trip_TripDraft) -> Bool {
    !isOffline && TripEditorGate.canTrack(trip: trip, support: TripTrackingStore.shared.support, isConfirmed: isConfirmed)
  }

  private func canEditDays(_ trip: Loci_Trip_TripDraft) -> Bool {
    !isOffline && TripEditorGate.canEditDays(trip: trip, support: TripTrackingStore.shared.support, isConfirmed: isConfirmed)
  }

  private var actions: TripEditorActions {
    TripEditorActions(current: { self.trip }, adopt: { await adopt($0) }, reload: { await reload() })
  }

  /// A conflict has reloaded the trip and says so; a failure is shown.
  /// `draft` is what a sheet had typed; it comes back once the alert is dismissed.
  private func handle(_ outcome: TripEditorActions.Outcome, draft: PendingDraft? = nil) {
    switch outcome {
    case .conflict: hasConflict = true
    case .failed(let message): error = message
    case .done, .unchanged: break
    }
    // Only a failed save that has typed text sets it; no other failure clears it.
    if outcome.keepsDraft, let draft { pendingDraft = draft }
  }

  /// A sheet whose save failed returns with the typed text, applied to the
  /// trip as just reloaded.
  private func presentPendingDraft() {
    guard let draft = pendingDraft, !hasConflict, error == nil else { return }
    pendingDraft = nil
    switch draft {
    case .rename(let title):
      renameDraft = title
      isRenamingTrip = true
    case let .note(stopID, text):
      guard let stop = trip?.days.flatMap(\.stops).first(where: { $0.id == stopID }) else { return }
      noting = .init(stop: stop, draft: text)
    }
  }

  // MARK: - Plan (dates, stays, flights)

  private func setDates(_ start: String, _ end: String) async {
    guard let trip else { return }
    var request = Loci_Trip_SetTripDatesRequest()
    request.tripID = trip.id
    request.startDate = start
    request.endDate = end
    request.baseVersion = trip.version
    await apply("Could not save the dates.", request) { await TripAPI.client.setTripDates(request: $0, headers: [:]) }
  }

  private func setStay(_ stay: Loci_Trip_TripStay) async {
    guard let trip else { return }
    var request = Loci_Trip_SetStayRequest()
    request.tripID = trip.id
    request.stay = stay
    request.baseVersion = trip.version
    await apply("Could not save the hotel.", request) { await TripAPI.client.setStay(request: $0, headers: [:]) }
  }

  private func addFlight(_ flight: Loci_Trip_TripFlight) async {
    guard let trip else { return }
    var request = Loci_Trip_AddFlightRequest()
    request.tripID = trip.id
    request.flight = flight
    request.baseVersion = trip.version
    await apply("Could not save the flight.", request) { await TripAPI.client.addFlight(request: $0, headers: [:]) }
  }

  private func removeFlight(_ id: String) async {
    guard let trip else { return }
    var request = Loci_Trip_RemoveFlightRequest()
    request.tripID = trip.id
    request.flightID = id
    request.baseVersion = trip.version
    await apply("Could not remove the flight.", request) { await TripAPI.client.removeFlight(request: $0, headers: [:]) }
  }

  // MARK: - Suggestions (planning together)

  /// A trip planned together has suggestions. So does the owner's own trip
  /// when a stop's place is shut all day: the server may be offering to move
  /// it to a day the place is open. Any other solo trip skips the call.
  private func loadProposals() async {
    guard !isOffline, let trip else { return }
    let mayHaveFix = isOwner && trip.hasShutStop
    guard isShared(trip) || mayHaveFix else { return }
    if let list = try? await TripProposalsAPI.list(tripID: trip.id) { proposals = list }
    // The server works a fix out behind the read that shows the shut stop,
    // so this first look can come back before it is stored. Look once more,
    // once per time the trip is opened.
    // It runs on its own so the rest of the page's loading does not wait.
    guard mayHaveFix, proposals.isEmpty, !lookedAgainForFix else { return }
    lookedAgainForFix = true
    let tripID = trip.id
    Task {
      try? await Task.sleep(for: .seconds(4))
      guard self.trip?.id == tripID, proposals.isEmpty else { return }
      if let list = try? await TripProposalsAPI.list(tripID: tripID) { proposals = list }
    }
  }

  private func suggest(_ change: SuggestedChange) async {
    guard let trip else { return }
    do {
      _ = try await TripProposalsAPI.propose(tripID: trip.id, baseVersion: trip.version, action: change.action)
      await loadProposals()
    } catch {
      self.error = error.userMessage
    }
  }

  /// The owner applies against the trip they see; a stale copy reloads.
  private func applyProposal(_ proposal: Loci_Chat_ActionProposal) async -> TripProposalsSection.Failure? {
    guard let trip else { return nil }
    do {
      let response = try await tripActions.apply(proposalID: proposal.id, option: nil, baseVersion: trip.version)
      // A co-planner gets no trip back (it is the owner's view); read it again.
      if response.hasTrip { await adopt(response.trip) } else { await reload() }
      await loadProposals()
      return nil
    } catch {
      if error.kind == .stale { await reload() }
      return error.tripPageFailure
    }
  }

  private func dismissProposal(_ proposal: Loci_Chat_ActionProposal) async -> String? {
    do {
      try await tripActions.dismiss(proposalID: proposal.id)
      proposals.removeAll { $0.id == proposal.id }
      return nil
    } catch {
      return "Couldn't turn this down. Try again."
    }
  }

  private func react(_ proposal: Loci_Chat_ActionProposal, _ value: Int32) async {
    guard let updated = try? await TripProposalsAPI.react(proposalID: proposal.id, value: value) else { return }
    if let index = proposals.firstIndex(where: { $0.id == updated.id }) { proposals[index] = updated }
  }

  // MARK: - Comments (planning together)

  /// Applying suggestions: the owner, or a co-planner the owner lets apply.
  private var mayApply: Bool {
    isOwner || trip?.viewerRole == .coPlanner && trip?.coPlannersMayApply == true
  }

  /// A trip someone else is on: a member's view, or an owner with members.
  private func isShared(_ trip: Loci_Trip_TripDraft) -> Bool { !isOwner || !trip.members.isEmpty }

  /// The latest page. Older pages loaded before are dropped: the list starts
  /// again from the newest, as it does on the web.
  private func loadComments() async {
    guard !isOffline, let trip, isShared(trip) else { return }
    if let page = try? await TripCommentsAPI.list(tripID: trip.id) {
      comments = page.comments
      commentsHasMore = page.hasMore
    }
  }

  /// The page before the oldest comment shown, put above it.
  private func loadOlderComments() async {
    guard let oldest = comments.first, oldest.hasCreatedAt else { return }
    guard let page = try? await TripCommentsAPI.list(tripID: tripID, before: oldest.createdAt) else { return }
    comments = Self.prepending(page.comments, to: comments)
    commentsHasMore = page.hasMore
  }

  /// Older comments above the ones shown, without repeating any.
  nonisolated static func prepending(_ older: [Loci_Trip_TripComment], to shown: [Loci_Trip_TripComment]) -> [Loci_Trip_TripComment] {
    let seen = Set(shown.map(\.id))
    return older.filter { !seen.contains($0.id) } + shown
  }

  private func postComment(_ body: String, stopID: String?) async -> String? {
    do {
      comments.append(try await TripCommentsAPI.add(tripID: tripID, body: body, stopID: stopID))
      return nil
    } catch {
      return error.userMessage
    }
  }

  private func deleteComment(_ comment: Loci_Trip_TripComment) async -> String? {
    do {
      try await TripCommentsAPI.delete(commentID: comment.id)
      comments.removeAll { $0.id == comment.id }
      return nil
    } catch {
      return error.userMessage
    }
  }

  /// A reported comment leaves the reporter's view at once, as on the server.
  private func reportComment(_ comment: Loci_Trip_TripComment, reason: String) async -> String? {
    do {
      try await TripCommentsAPI.report(commentID: comment.id, reason: reason)
      comments.removeAll { $0.id == comment.id }
      return nil
    } catch {
      return error.userMessage
    }
  }

  /// Blocking hides both sides' comments; the list is read again to match.
  private func blockAuthor(_ comment: Loci_Trip_TripComment) async -> String? {
    do {
      try await SocialAPI.block(userID: comment.author.id)
      comments.removeAll { $0.author.id == comment.author.id }
      await loadComments()
      return nil
    } catch {
      return error.userMessage
    }
  }

  /// A trip brief that saw a closed stop opens here on the swap picker: a
  /// replace for the owner, a suggested swap for a co-planner. A viewer, or a
  /// stop that has since gone, just shows the trip.
  private func openSwapFromBrief() {
    guard let stopID = swapStopID, let trip else { return }
    swapStopID = nil
    guard canChange, trip.days.contains(where: { $0.stops.contains { $0.id == stopID } }) else { return }
    picking = .replace(stopID: stopID)
  }
}

extension TripEditorView {
  /// GetTrip through the cache; also what the conflict alert's Reload runs.
  private func reload() async {
    let old = trip
    var request = Loci_Trip_GetTripRequest()
    request.tripID = tripID
    let sent = request
    let answer = await cacheThrough(
      Loci_Trip_TripDraft.self,
      kind: .trip,
      id: tripID,
      onCached: { trip = TripCopy.newer($0.value, than: trip) }
    ) {
      try await rpc("Could not load the trip.", sent) { await TripAPI.client.getTrip(request: $0, headers: [:]) }
    }
    loaded = TripCopy.newest(answer, shown: trip)
    if let value = loaded?.value {
      trip = value
      // The answer came after an edit made meanwhile, and went into the copy.
      if let late = answer.value, late.version < value.version { try? await LocalCache.shared.put(value, kind: .trip, id: tripID) }
      onTrip(value)
      await actions.syncLists(from: old, to: value)
    } else if case .missing(let reason) = loaded {
      error = reason.userMessage
    }
  }

  /// Take the server's trip as the new truth; the copy follows it, before the
  /// lists are told (which waits on fetching "all").
  private func adopt(_ next: Loci_Trip_TripDraft, touchesLists: Bool = false) async {
    let old = trip
    trip = next
    loaded = .fresh(next)
    onTrip(next)
    if !isOffline { try? await LocalCache.shared.put(next, kind: .trip, id: tripID) }
    await actions.syncLists(from: old, to: next, touchesLists: touchesLists)
  }
}
