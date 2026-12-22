import EventKit
import Foundation
import LociConnectProto
import SwiftProtobuf

/// Device-local Apple Calendar. No server tokens — EventKit only.
@MainActor public final class AppleCalendar {
  public static let shared = AppleCalendar()
  static let calendarTitle = "Lugarly"
  /// What the calendar was called before the app was renamed.
  static let formerTitle = "Loci"

  private let store = EKEventStore()

  public var authorizationStatus: EKAuthorizationStatus {
    EKEventStore.authorizationStatus(for: .event)
  }

  public var isAuthorized: Bool { authorizationStatus == .fullAccess }

  public func requestAccess() async throws -> Bool {
    try await store.requestFullAccessToEvents()
  }

  public func events(from start: Date, to end: Date) -> [EKEvent] {
    guard isAuthorized else { return [] }
    let pred = store.predicateForEvents(withStart: start, end: end, calendars: nil)
    return store.events(matching: pred)
  }

  /// One event per dated day. Writing the same trip again replaces its events
  /// rather than adding a second set: each carries the trip's `loci://trips/<id>`
  /// link, and the Loci calendar's events with that link go first.
  public func writeTrip(_ trip: Loci_Trip_TripDraft) throws {
    guard isAuthorized else { throw APIError.custom("Calendar access was not granted.") }
    let cal = try lociCalendar()
    let link = trip.id.isEmpty ? nil : URL(string: "loci://trips/\(trip.id)")
    let days = trip.days.filter(\.hasDate)
    let dates = days.map { Date(timeIntervalSince1970: TimeInterval($0.date.seconds)) }
    do {
      if let link {
        for old in events(linkedTo: [link], in: cal, around: dates) { try store.remove(old, span: .thisEvent, commit: false) }
      }
      for (day, start) in zip(days, dates) {
        let event = EKEvent(eventStore: store)
        event.calendar = cal
        event.title = trip.title.isEmpty ? (trip.cityName.isEmpty ? "Lugarly trip" : "Trip to \(trip.cityName)") : trip.title
        event.startDate = start
        event.endDate = start.addingTimeInterval(8 * 60 * 60)
        event.isAllDay = day.stops.isEmpty
        event.location = day.cityName.isEmpty ? trip.cityName : day.cityName
        event.notes = "Day \(day.dayNumber) · Lugarly"
        event.url = link
        try store.save(event, span: .thisEvent, commit: false)
      }
      try store.commit()
    } catch {
      store.reset()
      throw error
    }
  }

  /// Events this app wrote for a trip, searched a year either side of its
  /// dates (and today), since re-pinned days may have moved.
  private func events(linkedTo links: Set<URL>, in cal: EKCalendar, around dates: [Date]) -> [EKEvent] {
    let now = Date()
    let year: TimeInterval = 365 * 24 * 60 * 60
    let start = min(dates.min() ?? now, now).addingTimeInterval(-year)
    let end = max(dates.max() ?? now, now).addingTimeInterval(year)
    let pred = store.predicateForEvents(withStart: start, end: end, calendars: [cal])
    return store.events(matching: pred).filter { event in event.url.map(links.contains) ?? false }
  }

  /// One event per stop, timed by `CalendarSchedule` (web's `.ics` from the
  /// Trip Kit). Returns how many events were written. With a `sessionID`, each
  /// event carries its day's link and those days' earlier events go first, so
  /// exporting a day again replaces it, wherever it was dated, and leaves the
  /// other days alone.
  @discardableResult func writeStops(_ events: [StopEvent], sessionID: String? = nil) throws -> Int {
    guard isAuthorized else { throw APIError.custom("Calendar access was not granted.") }
    let cal = try lociCalendar()
    func link(_ stop: StopEvent) -> URL? { sessionID.flatMap { CalendarSchedule.dayLink(sessionID: $0, dayNumber: stop.dayNumber) } }
    do {
      let links = Set(events.compactMap(link))
      if !links.isEmpty {
        for old in self.events(linkedTo: links, in: cal, around: events.map(\.start)) { try store.remove(old, span: .thisEvent, commit: false) }
      }
      for stop in events {
        let event = EKEvent(eventStore: store)
        event.calendar = cal
        event.title = stop.title
        event.startDate = stop.start
        event.endDate = stop.end
        event.location = stop.location
        event.notes = stop.notes.isEmpty ? "Lugarly" : "\(stop.notes)\n\nLoci"
        event.url = link(stop)
        try store.save(event, span: .thisEvent, commit: false)
      }
      try store.commit()
    } catch {
      store.reset()
      throw error
    }
    return events.count
  }

  /// The calendar this app writes to: the current name first, then the one from
  /// before the rename, so nobody's trips end up split over two calendars.
  static func appCalendar(in calendars: [EKCalendar]) -> EKCalendar? {
    calendars.first { $0.title == calendarTitle } ?? calendars.first { $0.title == formerTitle }
  }

  private func lociCalendar() throws -> EKCalendar {
    if let existing = Self.appCalendar(in: store.calendars(for: .event)) {
      if existing.title != Self.calendarTitle, !existing.isImmutable {
        existing.title = Self.calendarTitle
        // The name is cosmetic: an account that refuses it keeps the old one.
        if (try? store.saveCalendar(existing, commit: true)) == nil { existing.reset() }
      }
      return existing
    }
    guard let source = store.defaultCalendarForNewEvents?.source ?? store.sources.first(where: { $0.sourceType == .local }) else {
      throw APIError.custom("No calendar source is available on this device.")
    }
    let cal = EKCalendar(for: .event, eventStore: store)
    cal.title = Self.calendarTitle
    cal.source = source
    try store.saveCalendar(cal, commit: true)
    return cal
  }
}
