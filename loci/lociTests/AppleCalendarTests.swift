import EventKit
import Testing

@testable import loci

@MainActor struct AppleCalendarTests {
  private func calendar(_ title: String, _ store: EKEventStore) -> EKCalendar {
    let cal = EKCalendar(for: .event, eventStore: store)
    cal.title = title
    return cal
  }

  /// The app was called Loci. Its calendar is found under either name, so a
  /// phone that had one does not get a second.
  @Test func findsTheCalendarFromBeforeTheRename() {
    let store = EKEventStore()
    let home = calendar("Home", store)
    let former = calendar("Loci", store)
    let current = calendar("Lugarly", store)
    #expect(AppleCalendar.appCalendar(in: [home, former])?.title == "Loci")
    #expect(AppleCalendar.appCalendar(in: [home, former, current])?.title == "Lugarly")
    #expect(AppleCalendar.appCalendar(in: [home]) == nil)
  }
}
