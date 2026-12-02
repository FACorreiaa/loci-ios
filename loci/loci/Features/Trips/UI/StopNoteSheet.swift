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

  init(stop: Loci_Trip_TripStop, onSave: @escaping (String) -> Void) {
    self.stop = stop
    self.onSave = onSave
    _text = State(initialValue: stop.userNote)
  }

  static func clamped(_ text: String) -> String { String(text.prefix(maxLength)) }

  /// Only a changed note is saved.
  static func shouldSave(original: String, edited: String) -> Bool {
    clamped(edited).trimmingCharacters(in: .whitespacesAndNewlines) != original
  }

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
        Text("\(text.count)/\(Self.maxLength)").lociCoordStyle(10)
      }
      .padding(16)
      .background(Color.lociPaper.ignoresSafeArea())
      .navigationTitle(stop.name)
      .navigationBarTitleDisplayMode(.inline)
      .onChange(of: text) { _, new in if new.count > Self.maxLength { text = Self.clamped(new) } }
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
        ToolbarItem(placement: .confirmationAction) { Button("Done", action: save) }
      }
    }
    .presentationDetents([.medium, .large])
  }

  private func save() {
    if Self.shouldSave(original: stop.userNote, edited: text) {
      onSave(Self.clamped(text).trimmingCharacters(in: .whitespacesAndNewlines))
    }
    dismiss()
  }
}
