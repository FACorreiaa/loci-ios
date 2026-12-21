extension TripEditorView {
  enum PendingDraft {
    case rename(String)
    case note(String, String)
  }

  enum PickerTarget: Identifiable {
    case add(dayID: String)
    case replace(stopID: String)

    var id: String {
      switch self {
      case .add(let dayID): "add-\(dayID)"
      case .replace(let stopID): "replace-\(stopID)"
      }
    }
  }
}
