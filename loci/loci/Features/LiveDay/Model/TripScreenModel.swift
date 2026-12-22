import Foundation
import LociConnectProto
import Observation

/// The walk over what is left, as the trip screen opens it: on a city, or on
/// the one the walk picks. Each opening is its own.
struct LeftoverRoute: Identifiable, Hashable {
  /// The city's key, which is empty for days with no city name.
  var city: String?
  /// Only back to the walk already running: there is nothing to open a new one on, or the switch is off.
  var returnsOnly = false
  /// The screen's own read of the trip was cut off, so the walk reads it first.
  var readsTrip = false
  var id = UUID().uuidString
}

/// What the trip screen shows: the trip's Day or its Overview, and the store
/// the Day draws from.
///
/// Where it starts is decided once, from the first copy of the trip in hand.
/// After that only the traveller changes sides: picking an empty day, or
/// removing a day's last stop, stays on Day.
@Observable @MainActor final class TripScreenModel {
  typealias Trip = Loci_Trip_TripDraft

  enum Tab: Hashable {
    case day
    case overview
  }

  let tripID: String
  /// Nil until the first copy of the trip says where to start.
  private(set) var tab: Tab?
  /// Nil while nothing is loaded, and for a trip with no days.
  private(set) var store: LiveDayStore?
  /// The stop Overview opens its swap picker on, once.
  private(set) var swapStopID: String?
  /// Suggestions waiting on the trip, which only Overview shows.
  private(set) var suggestions = 0
  /// The Fix my day chip a link chose. Kept only when the first trip has a
  /// today the chips are offered on and the switch is on; nothing here sends a fix.
  private(set) var fix: FixPreselect?
  /// What the server knows of the owner's trip beyond the trip itself.
  let progress: TripProgressModel
  /// The server took a tick the lists have not been told of.
  private(set) var hasTicked = false
  /// The walk over what is left, while it is open.
  var leftovers: LeftoverRoute?

  /// Overview tells the lists about its own edits.
  @ObservationIgnored private var isFromOverview = false
  @ObservationIgnored private var hasReadAfterTick = false
  /// The server's answer to `load()` was taken, and no tick has been answered
  /// since: the store's server copy is the server's own word, and may be healed.
  /// Spent once `loadProgress()` has used it.
  @ObservationIgnored private var isFresh = false
  /// A tick was answered on this screen, perhaps while the trip was still being
  /// read: that answer may be from before it, so nothing is healed here.
  @ObservationIgnored private var isPastHealing = false
  @ObservationIgnored private let environment: LiveDayEnvironment
  /// The day a link named, instead of the opening rule's. An empty one, or
  /// one spent travelling, starts on Overview like any other.
  @ObservationIgnored private let dayID: String?
  @ObservationIgnored private let highlights: TripEditHighlights
  @ObservationIgnored private let feedback: PointsFeedback
  /// One per screen, so a trip is healed at most once here.
  @ObservationIgnored private let finishHeal: FinishHeal
  @ObservationIgnored private let fixMyDay: @MainActor () -> Bool
  @ObservationIgnored private let fixWait: @MainActor (@MainActor () -> Bool) async -> Void
  /// Whether the switch already has an answer (cached or fresh): then there is nothing to wait for.
  @ObservationIgnored private let switchKnown: @MainActor () -> Bool
  /// The city of a leftovers walk of this trip that was cut off.
  @ObservationIgnored private let resumeLeftCity: @MainActor (String) -> String?
  @ObservationIgnored private let stopWalk: StopWalk
  /// The first read of the trip has not ended, or was cut off by a screen over this one. A
  /// failure is an end: the phone is offline.
  @ObservationIgnored private var isTripUnread = true
  /// Pick up reads the trip in place of `load()`, which it cuts off.
  @ObservationIgnored private var isReadByWalk = false

  init(
    tripID: String,
    opensOn tab: Tab? = nil,
    swapStopID: String? = nil,
    dayID: String? = nil,
    fix: FixPreselect? = nil,
    fixMyDay: @escaping @MainActor () -> Bool = { EntitlementsStore.shared.fixMyDay },
    fixWait: @escaping @MainActor (@MainActor () -> Bool) async -> Void = { await TripScreenModel.waitForSwitch($0) },
    switchKnown: @escaping @MainActor () -> Bool = { EntitlementsStore.shared.hasAnswer },
    environment: LiveDayEnvironment,
    highlights: TripEditHighlights = .shared,
    feedback: PointsFeedback = .shared,
    resumeLeftCity: @escaping @MainActor (String) -> String? = { WalkResume.leftCity(toResumeIn: $0) },
    stopWalk: StopWalk = .shared
  ) {
    self.tripID = tripID
    self.highlights = highlights
    self.feedback = feedback
    progress = TripProgressModel(tripID: tripID, client: environment.progress, switchOn: environment.tripProgress)
    finishHeal = FinishHeal(completeDay: environment.progress.completeDay)
    self.swapStopID = swapStopID
    self.dayID = dayID
    self.environment = environment
    self.fixMyDay = fixMyDay
    self.fixWait = fixWait
    self.switchKnown = switchKnown
    self.resumeLeftCity = resumeLeftCity
    self.stopWalk = stopWalk
    // Overview has no chips, so a link that names a side keeps no fix.
    self.fix = tab == nil ? fix : nil
    // A brief's "swap this stop" opens the picker, which lives in Overview. A fix
    // link waits for the first trip to say whether it opens today instead.
    self.tab = swapStopID == nil || self.fix != nil ? tab : .overview
  }

  /// A cold launch makes this screen before the cached plan is applied: wait
  /// for the switch, but never past `bound`.
  static func waitForSwitch(
    _ isOn: @MainActor () -> Bool, bound: Duration = .seconds(1), poll: Duration = .milliseconds(25)
  ) async {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: bound)
    while !isOn(), clock.now < deadline, !Task.isCancelled {
      try? await Task.sleep(for: poll)
    }
  }

  /// What the Day's other tab is called: how much waits there, when something does.
  var overviewTitle: String {
    suggestions > 0 ? String(localized: "Overview (\(suggestions))") : String(localized: "Overview")
  }

  var overviewSpoken: String {
    guard suggestions > 0 else { return String(localized: "Overview") }
    return String(AttributedString(localized: "Overview, ^[\(suggestions) suggestion](inflect: true) waiting").characters)
  }

  // MARK: Loading

  /// The phone's copy first, then the server's on top of it. It waits for
  /// nothing of trip progress: a search's page shows its day once this ends.
  func load() async {
    guard store == nil else { return }
    // Only before the first answer: a cached or fresh plan already says whether the switch is on.
    if fix != nil, !switchKnown() { await fixWait(fixMyDay) }
    if let cache = environment.tripCache {
      let loaded = await cacheThrough(Trip.self, kind: .trip, id: tripID, cache: cache, onCached: { self.adopt($0.value) }) {
        try await self.environment.loadTrip(self.tripID)
      }
      let isCutOff = Task.isCancelled && loaded.staleSince != nil
      // The walk that covers the screen has read the trip: the phone's older copy must not undo
      // that, nor a read that was only cut off say the phone is offline.
      if isCutOff, isReadByWalk { return }
      isTripUnread = isCutOff
      guard let trip = loaded.value else {
        // Nothing to draw a day from. Overview says what went wrong.
        tab = tab ?? .overview
        return
      }
      adopt(trip)
      // The read was answered after an edit made here: the phone's copy goes
      // back to the newer trip.
      if let server = store?.queue.server, server.version > trip.version { await keep(server) }
      // A copy the server did not confirm: ticks are kept, reordering waits.
      store?.setOffline(loaded.staleSince != nil)
      isFresh = loaded.staleSince == nil && wasTaken(trip)
    } else {
      if let trip = try? await environment.loadTrip(tripID) {
        adopt(trip)
        isFresh = wasTaken(trip)
        isTripUnread = false
      } else {
        tab = tab ?? .overview
      }
      store?.setOffline(environment.isOffline)
    }
    await countSuggestions()
    resumeLeftovers()
  }

  /// Whether the store took the server's answer. One older than the trip in hand
  /// is refused, and that trip may have a tick written into it.
  private func wasTaken(_ answer: Trip) -> Bool {
    store.map { $0.queue.server.version <= answer.version } ?? true
  }

  /// After every `load()` of a screen that shows progress: what the server knows
  /// of the owner's trip, then the stamps an old trip never got. It heals the
  /// newest trip the server gave, and only while no tick has been written into
  /// that copy: one that has been looks "nothing open, not finished" until the
  /// finish is read. (Offline, Overview may hand over a copy with another screen's
  /// tick in it. The server took that tick, so what is sent is still true.)
  func loadProgress() async {
    guard isFresh, let store, TripProgressGate.isOwner(store.queue.server), environment.tripProgress() else { return }
    let isAnswered = await progress.load(isOwner: true)
    // No answer, so the server may have no trip progress, which stamping a day
    // would not say. Or another screen covered this one. The rest waits for
    // when the screen is back.
    guard isAnswered, !Task.isCancelled else { return }
    // A tick may have been answered meanwhile, and that call may have said the
    // server has no trip progress.
    // Marks noted without a read since wait for one: the heal is not spent on them.
    guard isFresh, environment.tripProgress(), !store.queue.holdsNotedHistory else { return }
    isFresh = false
    guard !isPastHealing else { return }
    let trip = store.queue.server
    guard let healed = await finishHeal.heal(trip) else { return }
    // A stamp may have earned something.
    progress.invalidate()
    guard let points = healed.finishPoints else { return }
    TickCelebration.finish(tripFinished: true, everyStop: false, points: points, tripTitle: trip.title, feedback: feedback)
    await store.reload()
  }

  /// A trip read from the server, here or in Overview. An older version than
  /// the one shown changes nothing.
  func adopt(_ trip: Trip) {
    if let store {
      store.queue.adopt(trip)
      return
    }
    let fixDay = fixToday(in: trip)
    var opening = LiveDayFormat.opening(for: trip)
    // A trip that opens on Overview still has a Day to switch to, if it has days.
    var shown = trip.days.min { $0.dayNumber < $1.dayNumber }?.id
    let named = trip.days.first { $0.id == dayID }
    if let named {
      opening = named.travelDay || named.stops.isEmpty ? .overview : .day(id: named.id)
      shown = named.id
    } else if case .day(let id) = opening {
      shown = id
    }
    if let fixDay { shown = fixDay.id }
    if let shown { makeStore(trip, dayID: shown) }
    if fixDay != nil, tab == nil {
      // The chips preselect on today's Day. The picker is theirs now.
      swapStopID = nil
      tab = .day
    } else if tab == nil {
      // No fix, or none that can run: the link is today's swap link.
      fix = nil
      let startsOnOverview = opening == .overview || store == nil || opensOnAnEdit(trip, opening: opening, isDayNamed: named != nil)
      tab = swapStopID != nil || startsOnOverview ? .overview : .day
    }
  }

  /// Today's day when a fix link can open it: the switch is on and the chips
  /// are offered on it. The chips' own rule, so routing and chips agree.
  private func fixToday(in trip: Trip) -> Loci_Trip_TripDay? {
    guard fix != nil, tab == nil, fixMyDay() else { return nil }
    return trip.days.first { FixDayGate.role(trip: trip, day: $0, switchOn: true) != nil }
  }

  /// An AI edit's stops are ringed on Overview, which scrolls to the first:
  /// open there, unless a link named a day, or the trip is live and opens on
  /// today's Day, which draws the rings too.
  private func opensOnAnEdit(_ trip: Trip, opening: LiveDayFormat.Opening, isDayNamed: Bool) -> Bool {
    let ringed = highlights.first(trip.id)
    guard !isDayNamed, ringed != nil else { return false }
    guard case .day(let id) = opening else { return true }
    return LiveDayFormat.today(in: trip)?.id != id
  }

  /// The trip as Overview has it now: an edit made there, its Undo, a version
  /// put back from history.
  func adoptFromOverview(_ trip: Trip) {
    isFromOverview = true
    defer { isFromOverview = false }
    adopt(trip)
  }

  private func makeStore(_ trip: Trip, dayID: String) {
    let store = LiveDayStore(
      trip: trip,
      dayID: dayID,
      client: environment.client,
      marks: environment.marks,
      cache: environment.cache,
      preferences: environment.preferences,
      outbox: environment.outbox,
      ledger: environment.ledger,
      orders: environment.orders,
      capability: environment.capability ?? .shared,
      places: environment.places,
      accountID: environment.accountID,
      // A walk keeps the store past this screen, and its ticks still say what they
      // paid. The switch is read at each tick; off, a tick shows what it always has.
      celebrate: { [weak self, environment, feedback] answer in
        let isOn = environment.tripProgress()
        TickCelebration.show(answer, progressOn: isOn, feedback: feedback)
        self?.noteTick(answer.response, progressOn: isOn)
      }
    )
    store.queue.onServerTrip = { [weak self] old, new in
      guard let self else { return }
      let tellsLists = !isFromOverview
      Task {
        await self.keep(new)
        if tellsLists { await self.environment.syncLists(old, new) }
      }
    }
    store.onMarked = { [weak self] in self?.readDraftBack() }
    self.store = store
  }

  /// What an answered tick made out of date: the lists, the progress and, for a
  /// finish, the trip. With the switch off nothing is read that was not before.
  private func noteTick(_ response: Loci_Gamification_MarkStopResponse, progressOn: Bool) {
    hasTicked = true
    isFresh = false
    isPastHealing = true
    progress.invalidate()
    guard progressOn, response.dayFinished || response.tripFinished || response.everyStop else { return }
    // The stamp is the server's. This read also says whether a draft was kept.
    hasReadAfterTick = true
    Task { await store?.reload() }
  }

  /// The screen went away: the lists read the ticks made here, once a visit.
  func left() async {
    guard hasTicked, environment.tripProgress() else { return }
    hasTicked = false
    await environment.refreshLists()
  }

  /// The phone's copy follows every trip the server returns, so Overview and
  /// the next opening start from it. Never an older one.
  private func keep(_ trip: Trip) async {
    guard let cache = environment.tripCache, let server = store?.queue.server, trip.version >= server.version else { return }
    try? await cache.put(server, kind: .trip, id: tripID)
  }

  /// The server keeps a draft on its first tick, and a tick answers with no
  /// trip to say so.
  private func readDraftBack() {
    guard let store, !hasReadAfterTick, !store.queue.server.hasSavedAt, store.canEdit else { return }
    hasReadAfterTick = true
    Task { await store.reload() }
  }

  /// The Day screen shows no suggestions, so Overview says how many there are.
  private func countSuggestions() async {
    guard let trip = store?.trip, !trip.members.isEmpty || trip.hasOwner || trip.hasShutStop else { return }
    if let count = await environment.suggestions(trip.id) { suggestions = count }
  }

  // MARK: Overview

  /// What Overview takes from the Day's store. Nil while there is none.
  var overviewLive: TripOverviewLive? {
    guard let store else { return nil }
    let environment = environment
    return TripOverviewLive(
      trip: { store.trip },
      reload: { [weak self] in
        self?.hasTicked = true
        await store.reload()
      },
      status: { store.status(ofStop: $0) },
      ticks: { day in
        let account = environment.accountID()
        guard store.canEdit, !account.isEmpty, day.tripID == store.trip.id, let dayID = day.tripDayID else { return nil }
        return WalkTicks(store: store, dayID: dayID, accountID: account)
      },
      markAnywhere: { await store.markAnywhere(stopID: $0, $1) },
      progressOn: { environment.tripProgress() },
      progress: progress,
      onPickUp: canPickUp ? { [weak self] in self?.pickUp() } : nil,
      isPickedUp: { [weak self] in self?.isPickedUp ?? false },
      noteSeen: { store.noteSeen($0) }
    )
  }

  // MARK: Pick up

  /// This trip's leftovers walk is running. It keeps its button, or it would have no End.
  private var isPickedUp: Bool { LeftoverWalk.isRunning(on: stopWalk, tripID: tripID) }

  /// The owner's, with the switch on or the walk running. A trip with no days has no store.
  private var canPickUp: Bool {
    guard let store else { return false }
    return TripProgressGate.isOwner(store.queue.server) && (environment.tripProgress() || isPickedUp)
  }

  /// Opens the walk over what is left. Only the header's button and a walk that was cut off do.
  func pickUp(city: String? = nil) {
    guard canPickUp, leftovers == nil, let store else { return }
    let opensNew = environment.tripProgress() && !Leftovers.stops(in: store.trip, statusOf: store.status(ofStop:)).isEmpty
    isReadByWalk = isTripUnread
    leftovers = LeftoverRoute(city: city, returnsOnly: isPickedUp && !opensNew, readsTrip: isTripUnread)
  }

  /// For the walk, when `load()` was cut off. The server's answer may be healed from once the
  /// screen is back, as `load()`'s own is. So is what a failure says of the network.
  func readTripAgain() async {
    guard let store, await store.reload(notesOffline: true) else { return }
    isTripUnread = false
    isFresh = true
  }

  /// A leftovers walk the app lost when it was killed opens again, on its city. Last in `load()`,
  /// because the walk covers this screen, and that ends the reads the screen began. A city with
  /// nothing to walk to any more is passed over: the walk would open on another one.
  private func resumeLeftovers() {
    guard !Task.isCancelled, let store, let city = resumeLeftCity(tripID) else { return }
    let left = Leftovers.stops(in: store.trip, statusOf: store.status(ofStop:))
    guard left.contains(where: { $0.cityKey == city && $0.coordinate != nil }) else { return }
    pickUp(city: city)
  }

  // MARK: Day and Overview

  /// The chips took the link: it is spent. A new mount of the chips (another
  /// day and back) must not preselect it or open the picker again.
  func fixFollowed() {
    fix = nil
  }

  /// Going to Overview, the order still waiting is saved first. Coming back,
  /// the Day reads the trip again as it appears (`LiveDayStore.start`).
  func show(_ next: Tab) async {
    guard next != tab else { return }
    if next == .overview { await store?.leave() }
    // The swap picker opens once; coming back to Overview must not reopen it.
    if tab == .overview { swapStopID = nil }
    // Nor does a fix link, coming back to the Day.
    if tab == .day { fix = nil }
    tab = next == .day && store == nil ? .overview : next
    if next == .day { await countSuggestions() }
  }
}
