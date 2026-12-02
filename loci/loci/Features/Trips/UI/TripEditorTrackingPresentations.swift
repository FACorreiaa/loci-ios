import LociConnectProto
import SwiftUI

/// The sheets and dialogs of the editor's trip-tracking controls, kept out of
/// `TripEditorView`.
struct TripEditorTrackingPresentations: ViewModifier {
  /// The stop whose note is being written.
  struct NoteTarget: Identifiable {
    let stop: Loci_Trip_TripStop
    /// What was typed, when the sheet comes back after a failed save.
    var draft: String?
    var id: String { stop.id }
  }

  let trip: Loci_Trip_TripDraft?
  @Binding var isRenaming: Bool
  let renameDraft: String?
  @Binding var isShowingHistory: Bool
  @Binding var isConfirmingDelete: Bool
  @Binding var noting: NoteTarget?
  @Binding var removingDay: Loci_Trip_TripDay?
  let onRename: (String) -> Void
  let onRestored: (Loci_Trip_TripDraft) -> Void
  let onNote: (String, String) -> Void
  let onRemoveDay: (Loci_Trip_TripDay) -> Void
  let onDelete: () -> Void

  func body(content: Content) -> some View {
    content
      .sheet(isPresented: $isRenaming) {
        if let trip { RenameTripSheet(trip: trip, draft: renameDraft, onSave: onRename) }
      }
      .sheet(isPresented: $isShowingHistory) {
        if let trip { TripHistorySheet(tripID: trip.id, currentVersion: trip.version, onRestored: onRestored) }
      }
      .sheet(item: $noting) { target in
        StopNoteSheet(stop: target.stop, draft: target.draft) { onNote(target.stop.id, $0) }
      }
      .confirmationDialog(
        "Delete this trip?",
        isPresented: $isConfirmingDelete,
        titleVisibility: .visible
      ) {
        Button("Delete trip", role: .destructive, action: onDelete)
      } message: {
        Text("Deleted trips are removed after 30 days.")
      }
      .confirmationDialog(
        removingDay.map(TripEditorGate.removeDayPrompt) ?? "",
        isPresented: Binding(get: { removingDay != nil }, set: { if !$0 { removingDay = nil } }),
        titleVisibility: .visible,
        presenting: removingDay
      ) { day in
        Button("Remove day \(day.dayNumber)", role: .destructive) { onRemoveDay(day) }
      }
  }
}

extension View {
  func tripEditorTrackingPresentations(_ modifier: TripEditorTrackingPresentations) -> some View { self.modifier(modifier) }
}
