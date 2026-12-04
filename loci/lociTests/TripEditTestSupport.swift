import Foundation
import LociConnectProto

@testable import loci

/// The `file_name` lint wants a type named after the file.
enum TripEditTestSupport {}

/// A scripted `StreamChat`: one script per call, in order. No network.
final class FakeChatStream: @unchecked Sendable {
  enum Step {
    case event(Loci_Chat_StreamEvent)
    case fail(any Error)
    /// Keeps the stream open until the reader is cancelled.
    case hang
  }

  private let lock = NSLock()
  private var scripts: [[Step]]
  private var opened: [Loci_Chat_ChatRequest] = []

  init(_ scripts: [[Step]]) { self.scripts = scripts }

  /// Every request opened, in order.
  var requests: [Loci_Chat_ChatRequest] {
    lock.lock()
    defer { lock.unlock() }
    return opened
  }

  var events: SearchSessionController.EventStream {
    { [self] request in
      let script = next(for: request)
      return AsyncThrowingStream { continuation in
        for step in script {
          switch step {
          case .event(let event): continuation.yield(event)
          case .fail(let error):
            continuation.finish(throwing: error)
            return
          case .hang:
            // Cancelling the reader terminates the stream; nothing else ends it.
            continuation.onTermination = { _ in continuation.finish() }
            return
          }
        }
        continuation.finish()
      }
    }
  }

  private func next(for request: Loci_Chat_ChatRequest) -> [Step] {
    lock.lock()
    defer { lock.unlock() }
    opened.append(request)
    return scripts.isEmpty ? [] : scripts.removeFirst()
  }
}

/// Stream events for trip turns, beside SearchStateTests' `Events`.
enum TripEvents {
  static func tripEdit(_ payload: Loci_Chat_TripEditPayload, message: String = "", id: String) -> Loci_Chat_StreamEvent {
    var event = Loci_Chat_StreamEvent()
    event.eventID = id
    event.message = message
    event.tripEdit = payload
    return event
  }

  static func tripPick(
    _ candidates: [Loci_Chat_TripCandidate], message: String = "Which trip do you mean?", id: String
  ) -> Loci_Chat_StreamEvent {
    var event = Loci_Chat_StreamEvent()
    event.eventID = id
    event.message = message
    event.tripPick.candidates = candidates
    return event
  }

  static func proposal(_ id: String, tripID: String, eventID: String) -> Loci_Chat_StreamEvent {
    var event = Loci_Chat_StreamEvent()
    event.eventID = eventID
    event.actionProposal.proposal.id = id
    event.actionProposal.proposal.tripID = tripID
    event.actionProposal.proposal.summary = "Set dates"
    return event
  }

  static func progress(_ stage: String, id: String) -> Loci_Chat_StreamEvent {
    var event = Loci_Chat_StreamEvent()
    event.eventID = id
    event.progress.stage = stage
    return event
  }

  // swiftlint:disable large_tuple
  static func payload(
    tripID: String = "t1",
    prior: Int64,
    applied: Int64,
    summary: String = "",
    added: [String] = [],
    changed: [String] = [],
    unresolved: [(query: String, city: String, day: Int32)] = [],
    awaitsOwner: Bool = false,
    trip: Loci_Trip_TripDraft? = nil
  ) -> Loci_Chat_TripEditPayload {
    var payload = Loci_Chat_TripEditPayload()
    payload.tripID = tripID
    payload.priorVersion = prior
    payload.appliedVersion = applied
    payload.summary = summary
    payload.addedStopIds = added
    payload.changedStopIds = changed
    payload.unresolved = unresolved.map { place in
      var item = Loci_Chat_UnresolvedPlace()
      item.query = place.query
      item.cityName = place.city
      item.dayNumber = place.day
      return item
    }
    payload.awaitsOwner = awaitsOwner
    if let trip { payload.trip = trip }
    return payload
  }

  /// A one-day trip whose stops are given by id, name and day number.
  static func trip(
    id: String = "t1",
    title: String = "Lisbon",
    version: Int64,
    stops: [(id: String, name: String, day: Int32)] = []
  ) -> Loci_Trip_TripDraft {
    var trip = Loci_Trip_TripDraft()
    trip.id = id
    trip.title = title
    trip.version = version
    for dayNumber in Set(stops.map(\.day)).sorted() {
      var day = Loci_Trip_TripDay()
      day.id = "\(id)-d\(dayNumber)"
      day.dayNumber = dayNumber
      day.stops = stops.filter { $0.day == dayNumber }.enumerated().map { index, stop in
        var item = Loci_Trip_TripStop()
        item.id = stop.id
        item.name = stop.name
        item.orderIndex = Int32(index)
        return item
      }
      trip.days.append(day)
    }
    return trip
  }
  // swiftlint:enable large_tuple
}

/// Values the injected closures record. They run off the main actor, so a lock guards them.
private final class HarnessRecorder: @unchecked Sendable {
  private let lock = NSLock()
  private var clock: Date
  private var sleeps: [Duration] = []
  private var links: [SessionLink] = []
  private var reads = 0

  init(clock: Date) { self.clock = clock }

  var now: Date { locked { clock } }
  var slept: [Duration] { locked { sleeps } }
  var notified: [SessionLink] { locked { links } }
  var sessionReads: Int { locked { reads } }

  func sleep(_ duration: Duration) {
    locked {
      sleeps.append(duration)
      let parts = duration.components
      clock = clock.addingTimeInterval(Double(parts.seconds) + Double(parts.attoseconds) / 1e18)
    }
  }

  func advance(_ seconds: TimeInterval) { locked { clock = clock.addingTimeInterval(seconds) } }

  func notify(_ link: SessionLink) { locked { links.append(link) } }
  func readSession() { locked { reads += 1 } }

  private func locked<T>(_ body: () -> T) -> T {
    lock.lock()
    defer { lock.unlock() }
    return body()
  }
}

/// A `SearchSessionController` with every seam closed: a scripted stream, a
/// temp-directory store, and a clock that only `sleep` moves.
@MainActor struct ControllerHarness {
  let controller: SearchSessionController
  let stream: FakeChatStream
  let store: SearchStore
  private let recorder: HarnessRecorder
  private let captures: CaptureLog
  private let appliedLog: AppliedLog

  /// What the injected sleep was asked for. It returns at once and moves the clock forward by that much.
  var slept: [Duration] { recorder.slept }
  /// What the injected notify was asked to post.
  var notified: [SessionLink] { recorder.notified }
  /// Calls to the session seam.
  var sessionReads: Int { recorder.sessionReads }
  /// What the injected capture was given.
  var captured: [AnalyticsEvent] { captures.events }
  /// What the injected applier was handed, in order.
  var applied: [TripEditModel] { appliedLog.edits }
  /// The controller's clock.
  var now: Date { recorder.now }

  /// Moves the controller's clock forward without a sleep.
  func advance(_ seconds: TimeInterval) { recorder.advance(seconds) }

  /// `envelope` is saved to the store before the controller is built, as if the app had been suspended mid-turn.
  /// `resendGate` holds every sleep, once recorded, until the test opens it.
  init(
    _ scripts: [[FakeChatStream.Step]],
    envelope: SearchEnvelope? = nil,
    session: @escaping @Sendable (String) async -> Loci_Chat_ChatSession? = { _ in nil },
    resendGate: ResendGate? = nil
  ) {
    let store = SearchStore(directory: FileManager.default.temporaryDirectory.appending(path: "loci-tests-\(UUID().uuidString)"))
    if let envelope { store.save(envelope) }
    let stream = FakeChatStream(scripts)
    let recorder = HarnessRecorder(clock: Date())
    let captures = CaptureLog()
    let appliedLog = AppliedLog()
    self.store = store
    self.stream = stream
    self.recorder = recorder
    self.captures = captures
    self.appliedLog = appliedLog
    controller = SearchSessionController(
      store: store,
      events: stream.events,
      notify: { link, _, _ in recorder.notify(link) },
      session: { id in
        recorder.readSession()
        return await session(id)
      },
      sleep: { duration in
        recorder.sleep(duration)
        await resendGate?.wait()
      },
      capture: { event, _ in captures.events.append(event) },
      now: { recorder.now },
      primesPush: false,
      applied: { appliedLog.edits.append($0) },
      // The live read is this simulator's APNs history.
      pushRegistered: { false }
    )
  }
}

/// Holds the harness's sleep, so a test can act while a re-send waits.
actor ResendGate {
  private var isOpen = false
  private var waiting: [CheckedContinuation<Void, Never>] = []

  func wait() async {
    guard !isOpen else { return }
    await withCheckedContinuation { waiting.append($0) }
  }

  func open() {
    isOpen = true
    for continuation in waiting { continuation.resume() }
    waiting.removeAll()
  }
}

@MainActor private final class CaptureLog {
  var events: [AnalyticsEvent] = []
}

@MainActor private final class AppliedLog {
  var edits: [TripEditModel] = []
}
