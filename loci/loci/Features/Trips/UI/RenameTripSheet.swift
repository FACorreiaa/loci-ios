import LociConnectProto
import SwiftUI

/// Renames a trip. The title is trimmed and must be 1 to 120 characters.
struct RenameTripSheet: View {
  static let maxLength = 120

  let trip: Loci_Trip_TripDraft
  let onSave: (String) -> Void

  @Environment(\.dismiss) private var dismiss
  @State private var title: String

  /// `draft` seeds the field when the sheet comes back after a failed rename.
  init(trip: Loci_Trip_TripDraft, draft: String? = nil, onSave: @escaping (String) -> Void) {
    self.trip = trip
    self.onSave = onSave
    _title = State(initialValue: draft ?? Self.shownTitle(trip))
  }

  private static func shownTitle(_ trip: Loci_Trip_TripDraft) -> String { trip.title.isEmpty ? trip.cityName : trip.title }

  static func hasChanges(original: String, edited: String) -> Bool { trimmed(edited) != trimmed(original) }

  static func trimmed(_ title: String) -> String { title.trimmingCharacters(in: .whitespacesAndNewlines) }

  static func isValid(_ title: String) -> Bool {
    let count = trimmed(title).count
    return count >= 1 && count <= maxLength
  }

  var body: some View {
    NavigationStack {
      Form {
        TextField("Trip name", text: $title)
          .submitLabel(.done)
          .onSubmit(save)
      }
      .navigationTitle("Rename trip")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
        ToolbarItem(placement: .confirmationAction) { Button("Save", action: save).disabled(!Self.isValid(title)) }
      }
    }
    .presentationDetents([.medium])
    .interactiveDismissDisabled(Self.hasChanges(original: Self.shownTitle(trip), edited: title))
  }

  private func save() {
    guard Self.isValid(title) else { return }
    onSave(Self.trimmed(title))
    dismiss()
  }
}
