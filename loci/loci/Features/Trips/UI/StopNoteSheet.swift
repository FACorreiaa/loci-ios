import LociConnectProto
import SwiftUI

/// A stop's own note, up to 2000 characters. It is saved on Done, not per
/// keystroke: each save is one of the trip's history snapshots.
struct StopNoteSheet: View {
  static let maxLength = 2000

  let stop: Loci_Trip_TripStop
  let onSave: (String) -> Void

  @Environment(\.dismiss) private var dismiss
  @State private var text: String

  /// `draft` seeds the text when the sheet comes back after a failed save.
  init(stop: Loci_Trip_TripStop, draft: String? = nil, onSave: @escaping (String) -> Void) {
    self.stop = stop
    self.onSave = onSave
    _text = State(initialValue: draft ?? stop.userNote)
  }

  /// The server counts runes, so the limit is in Unicode scalars, not Characters.
  static func scalarCount(_ text: String) -> Int { text.unicodeScalars.count }

  static func clamped(_ text: String) -> String {
    scalarCount(text) <= maxLength ? text : String(String.UnicodeScalarView(text.unicodeScalars.prefix(maxLength)))
  }

  /// Only a changed note is saved.
  static func hasChanges(original: String, edited: String) -> Bool {
    clamped(edited).trimmingCharacters(in: .whitespacesAndNewlines) != original
  }

  static func shouldSave(original: String, edited: String) -> Bool { hasChanges(original: original, edited: edited) }

  var body: some View {
    NavigationStack {
      VStack(alignment: .trailing, spacing: 8) {
        TextEditor(text: $text)
          .font(.lociBody())
          .foregroundStyle(Color.lociInk)
          .scrollContentBackground(.hidden)
          .padding(8)
          .background(Color.lociCard, in: RoundedRectangle(cornerRadius: 12))
          .accessibilityLabel("Note")
        Text("\(Self.scalarCount(text))/\(Self.maxLength)").lociCoordStyle(10)
      }
      .padding(16)
      .background(Color.lociPaper.ignoresSafeArea())
      .navigationTitle(stop.name)
      .navigationBarTitleDisplayMode(.inline)
      .onChange(of: text) { _, new in if Self.scalarCount(new) > Self.maxLength { text = Self.clamped(new) } }
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
        ToolbarItem(placement: .confirmationAction) { Button("Done", action: save) }
      }
    }
    .presentationDetents([.medium, .large])
    // A swipe down must not throw the text away; Cancel does it on purpose.
    .interactiveDismissDisabled(Self.hasChanges(original: stop.userNote, edited: text))
  }

  private func save() {
    if Self.shouldSave(original: stop.userNote, edited: text) {
      onSave(Self.clamped(text).trimmingCharacters(in: .whitespacesAndNewlines))
    }
    dismiss()
  }
}
