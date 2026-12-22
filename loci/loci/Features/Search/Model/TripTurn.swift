import Foundation
import LociConnectProto

/// Where a chat request was typed, so a trip edit it proposes is drawn there and nowhere else.
/// Set on a request means "this surface can draw trip edits".
nonisolated enum TripTurnSurface: Equatable, Sendable, Codable {
  case discover, assistant, results(sessionId: String), planner(tripId: String)
}

/// The edited-trip card's view of a `TripEditPayload`.
nonisolated struct TripEditModel: Equatable, Sendable {
  enum State: Equatable, Sendable { case applied, unchanged, notFound, failed }

  struct Stop: Equatable, Sendable, Identifiable {
    let id: String
    let name: String
    let dayNumber: Int
  }

  /// The request id (chat) or "tripID:appliedVersion" (Ask Loci).
  let key: String
  let tripID: String
  let tripTitle: String?
  let state: State
  /// `payload.summary`, else the event message. Display only: it never decides the state.
  let summary: String
  let added: [Stop]
  let changed: [Stop]
  let unresolved: [Loci_Chat_UnresolvedPlace]
  let awaitsOwner: Bool
  let priorVersion: Int64
  let appliedVersion: Int64
  /// Nil for a co-planner, whose change goes to the owner as a suggestion.
  let trip: Loci_Trip_TripDraft?
  /// One line per Fix my day change: the server's `why`, never rebuilt from minutes.
  let fixLines: [FixLine]
  let finish: Loci_Trip_DayFinish?
  /// This edit is a Fix my day result (it has changes or a finish).
  let isFix: Bool
  /// The day the finish belongs to; nil when unknown.
  let finishDayNumber: Int?

  struct FixLine: Equatable, Sendable, Identifiable {
    let id: String
    let why: String
    let hoursUnverified: Bool
  }

  var canUndo: Bool { state == .applied && !awaitsOwner && trip != nil }

  init(_ payload: Loci_Chat_TripEditPayload, message: String, key: String) {
    self.key = key
    tripID = payload.tripID
    trip = payload.hasTrip ? payload.trip : nil
    tripTitle = trip.flatMap { $0.title.isEmpty ? nil : $0.title }
    summary = payload.summary.isEmpty ? message : payload.summary
    unresolved = payload.unresolved
    awaitsOwner = payload.awaitsOwner
    priorVersion = payload.priorVersion
    appliedVersion = payload.appliedVersion
    // Ruling 1: versions, then not-found places, then an empty summary. The message never decides.
    if payload.priorVersion != payload.appliedVersion {
      state = .applied
    } else if !payload.unresolved.isEmpty {
      state = .notFound
    } else if payload.summary.isEmpty {
      state = .failed
    } else {
      state = .unchanged
    }
    var held: [String: Stop] = [:]
    for day in trip?.days ?? [] {
      for stop in day.stops { held[stop.id] = Stop(id: stop.id, name: stop.name, dayNumber: Int(day.dayNumber)) }
    }
    let addedStops = payload.addedStopIds.compactMap { held[$0] }
    let addedIDs = Set(addedStops.map(\.id))
    added = addedStops
    changed = payload.changedStopIds.filter { !addedIDs.contains($0) }.compactMap { held[$0] }
    fixLines = Self.lines(payload.changes)
    finish = payload.hasFinish ? payload.finish : nil
    isFix = !payload.changes.isEmpty || payload.hasFinish
    // The web rule: the first change that is neither a move nor a replacement.
    let anchor = payload.changes.first { $0.kind != .movedDay && $0.kind != .replaced }
    finishDayNumber = anchor.flatMap { held[$0.stopID]?.dayNumber }
  }

  /// A Fix my day result, as the edit card shows it.
  init(fix response: Loci_Trip_FixDayResponse, tripID: String, dayID: String, key: String) {
    self.key = key
    self.tripID = tripID
    trip = response.hasTrip ? response.trip : nil
    tripTitle = trip.flatMap { $0.title.isEmpty ? nil : $0.title }
    summary = response.summary
    unresolved = []
    awaitsOwner = false
    priorVersion = response.priorVersion
    appliedVersion = response.appliedVersion
    state = !response.nothingToDo && response.priorVersion != response.appliedVersion ? .applied : .unchanged
    var held: [String: Stop] = [:]
    for day in trip?.days ?? [] {
      for stop in day.stops { held[stop.id] = Stop(id: stop.id, name: stop.name, dayNumber: Int(day.dayNumber)) }
    }
    let replaced = response.changes.filter { $0.kind == .replaced }
    added = replaced.compactMap { held[$0.newStopID] }
    changed = response.changes.filter { $0.kind != .replaced }.compactMap { held[$0.stopID] }
    fixLines = Self.lines(response.changes)
    finish = response.hasFinish ? response.finish : nil
    isFix = true
    finishDayNumber = trip?.days.first { $0.id == dayID }.map { Int($0.dayNumber) }
  }

  private static func lines(_ changes: [Loci_Trip_FixChange]) -> [FixLine] {
    changes.map { FixLine(id: "\($0.stopID):\($0.kind.rawValue)", why: $0.why, hoursUnverified: $0.hoursUnverified) }
  }
}

/// One chat request's trip answer: the cards its events drew, and what it says about the run.
nonisolated struct TripTurn: Equatable, Sendable {
  /// `searchLimit`: the search quota where no page's rail shows it (a panel, or under a card).
  enum Notice: Equatable, Sendable { case editLimit(String), searchLimit(String), inFlight(String), dropped(String), failed(String) }

  var requestId: String
  var text: String
  var surface: TripTurnSurface
  var edit: TripEditModel?
  var pick: [Loci_Chat_TripCandidate] = []
  var pickTitle = ""
  var pickedTripID: String?
  var proposals: [Loci_Chat_ActionProposal] = []
  var searchedInstead = false
  var notice: Notice?
  /// False once any event other than trip_edit, trip_pick, action_proposal, complete or error arrives.
  var onlyTripEvents = true
  /// Events of this request.
  var received = 0
  /// This request's `complete` arrived.
  var done = false

  var hasCards: Bool { edit != nil || !pick.isEmpty || !proposals.isEmpty }
  var showsHandledCopy: Bool { done && onlyTripEvents && !hasCards && notice == nil }
  var isVisible: Bool { hasCards || notice != nil || showsHandledCopy }
  var pickedTitle: String? {
    guard let pickedTripID else { return nil }
    return pick.first { $0.tripID == pickedTripID }?.title
  }

  init(requestId: String, text: String, surface: TripTurnSurface) {
    self.requestId = requestId
    self.text = text
    self.surface = surface
  }

  mutating func fold(_ event: Loci_Chat_StreamEvent) {
    received += 1
    switch event.payload {
    case .tripEdit(let payload):
      // A continuation's replay replaces the card but keeps the key it first had.
      edit = TripEditModel(payload, message: event.message, key: edit?.key ?? requestId)
    case .tripPick(let payload):
      pick = payload.candidates
      pickTitle = event.message.isEmpty ? TripEditCopy.pickFallback : event.message
    case .actionProposal(let wrapper):
      if wrapper.hasProposal, !proposals.contains(where: { $0.id == wrapper.proposal.id }) {
        proposals.append(wrapper.proposal)
      }
    case .complete:
      done = true
    case .error:
      break
    default:
      onlyTripEvents = false
    }
  }

  /// A continuation: a new id and a fresh run. The cards stay.
  mutating func begin(requestId: String) {
    self.requestId = requestId
    onlyTripEvents = true
    received = 0
    done = false
    notice = nil
  }

  static func isTripEvent(_ payload: Loci_Chat_StreamEvent.OneOf_Payload) -> Bool {
    switch payload {
    case .tripEdit, .tripPick, .actionProposal: true
    default: false
    }
  }
}

/// Every string the trip cards show. Views and tests read them from here.
nonisolated enum TripEditCopy {
  static let handled = "That's already been handled."
  static let failedFallback = "I couldn't work that change out. Nothing was changed."
  static let pickFallback = "Which trip do you mean?"
  static let dropped = "The connection dropped before Lugarly answered. Try again."
  static let aborted = "Still working on your last message. Try again in a moment."
  /// A trip turn the traveller stopped: Try again re-sends it under the same id (ruling 2026-12-09).
  static let stopped = "Stopped."
  static let editLimitFallback = "You've used today's AI edits. You can still edit the trip by hand, or try again tomorrow."
  static let replanLimitFallback = "You've used today's AI re-plans. Try again tomorrow."

  static let tripUpdated = "Trip updated"
  static let notFoundTitle = "Couldn't find those places"
  static let unchangedTitle = "Nothing to change"
  static let nothingChanged = "Nothing was changed."
  static let added = "Added"
  static let changed = "Changed"
  static let couldntFind = "Couldn't find"
  static let notAddedNote = "These weren't added. Check the spelling, or add them on the trip page."
  static let coPlanner = "You're a co-planner on this trip, so your changes go to the owner as suggestions."
  static let proposalSent = "Sent to the trip's planner. It's on the trip page for everyone to see."

  static let undo = "Undo"
  static let undoing = "Undoing…"
  static let undone = "Undone. Your trip is back to how it was."
  static let undoStale = "This trip has changed since, so Undo can't put it back. Open History on the trip to restore an earlier version."
  static let undoFailed = "Couldn't undo. Try again."
  static let toastUndone = "Change undone"
  static let toastStale = "This trip has changed since. Use History on the trip to go back."

  // Fix my day (design section 4, verbatim; shared with web).
  static let fixSection = "Fix my day"
  static let fixRunningLate = "Running late"
  static let fixRaining = "Raining"
  static let fixClosed = "This is closed"
  static let fixCutOne = "Cut one"
  static let suggestFix = "Suggest a fix"
  static let closedPickerTitle = "Which stop is closed?"
  static let closedPickerConfirm = "Fix it"
  static let fixWorking = "Fixing your day…"
  static let fixUndoStale = "This trip has changed since. Re-open the skipped stops on the day, or use History to go back."
  static let hoursNotVerified = "hours not verified"
  static let fixOffline = "Fix my day needs a connection."
  static let fixProposalSent = "Sent to the trip's planner."
  static let fixConflict = "This trip changed. Try again."
  static let fixFailed = "Couldn't fix the day. Nothing was changed."
  static let fixNotToday = "Fix my day only works on today's plan."
  static let fixUnavailable = "Fix my day isn't available right now."
  static let dismiss = "Dismiss"

  static func dayFinished(_ number: Int) -> String { "Day \(number) finished" }

  /// The chip's label: "Day n finished" only when the day finished and n is known.
  static func finishLabel(_ finish: Loci_Trip_DayFinish, day: Int?) -> String {
    guard finish.dayFinished, let day else { return fixSection }
    return dayFinished(day)
  }

  /// A stop row's accessibility value while its ring shows.
  static let addedByLoci = "Added by Lugarly"
  static let changedByLoci = "Changed by Lugarly"

  static let searchedInstead = "Searched instead"
  static let keepsChange = "Your trip keeps this change. Undo it if you didn't want it."

  static let replacePlanNote = "You can get your current plan back from History."
  static let replacePlanConfirm = "Replace plan"
  static let replacePlanDismiss = "Keep my plan"
  static let planReplaced = "Plan replaced."

  static let openTrip = "Open trip"
  static let searchInsteadAction = "Search instead"
  static let tryAgain = "Try again"
  static let seeProPlans = "See Pro plans"

  /// The server's words, else ours: an empty message is no message (a limit or busy notice must never be blank).
  static func server(_ message: String?, else fallback: String) -> String {
    guard let message, !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return fallback }
    return message
  }

  /// A failed card has no title of its own.
  static func title(_ edit: TripEditModel) -> String? {
    switch edit.state {
    case .applied: tripUpdated
    case .notFound: notFoundTitle
    case .unchanged: unchangedTitle
    case .failed: nil
    }
  }

  /// "LX Factory · Day 2"
  static func stopLine(_ stop: TripEditModel.Stop) -> String { "\(stop.name) · Day \(stop.dayNumber)" }

  /// "\"Pasteis de Belem\" in Lisbon, day 2"; the city and the day only when set.
  static func unresolvedLine(_ place: Loci_Chat_UnresolvedPlace) -> String {
    var line = "\"\(place.query)\""
    if !place.cityName.isEmpty { line += " in \(place.cityName)" }
    if place.dayNumber > 0 { line += ", day \(place.dayNumber)" }
    return line
  }

  /// "Lisbon · 3 days · Saved"; "Porto · 1 day · Draft"
  static func candidateLine(_ candidate: Loci_Chat_TripCandidate) -> String {
    "\(candidate.cityName) · \(count(Int(candidate.dayCount), "day")) · \(candidate.hasSavedAt ? "Saved" : "Draft")"
  }

  /// "You picked Lisbon."
  static func picked(_ title: String) -> String { "You picked \(title)." }

  /// The server's summary, else "Replace your plan with this: 3 days, 12 stops."
  static func replacePlan(_ action: Loci_Chat_ReplacePlanAction, summary: String) -> String {
    guard summary.isEmpty else { return summary }
    return "Replace your plan with this: \(count(Int(action.dayCount), "day")), \(count(Int(action.stopCount), "stop"))."
  }

  private static func count(_ number: Int, _ noun: String) -> String { "\(number) \(noun)\(number == 1 ? "" : "s")" }
}
