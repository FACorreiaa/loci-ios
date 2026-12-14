import LociConnectProto
import SwiftUI

/// What the edited-trip card says and offers, for one edit and its undo status
/// (design section 2). Pure, so the card is tested without rendering.
nonisolated struct TripEditCardLayout: Equatable, Sendable {
  enum Button: Equatable, Sendable { case openTrip, undo, searchInstead }

  /// One line of the card. The role only says how it is drawn.
  struct Row: Equatable, Sendable {
    enum Role: Equatable, Sendable {
      /// The card's own words: the summary, the trip title.
      case body
      /// "Added", "Changed", "Couldn't find".
      case heading
      /// A stop or a place under a heading.
      case item
      /// A quieter line: an explanation or where the card stands.
      case note
      /// Something went wrong and can be tried again.
      case alert
    }

    let text: String
    let role: Role
  }

  /// Nil on a failed card, which has no title of its own.
  let title: String?
  let rows: [Row]
  let buttons: [Button]

  var lines: [String] { rows.map(\.text) }

  init(_ edit: TripEditModel, undo: TripEditUndo.Status, searchedInstead: Bool, offersSearch: Bool) {
    title = TripEditCopy.title(edit)
    // Only an edit that can be undone has anything to say about Undo.
    let status = edit.canUndo ? undo : .idle
    var rows = Self.rows(edit) + Self.undoRows(status, isFix: edit.isFix)
    if edit.awaitsOwner { rows.append(Row(text: TripEditCopy.coPlanner, role: .note)) }
    if searchedInstead {
      rows.append(Row(text: TripEditCopy.searchedInstead, role: .note))
      if edit.canUndo, status != .undone, status != .stale { rows.append(Row(text: TripEditCopy.keepsChange, role: .note)) }
    }
    var buttons = Self.buttons(edit, status: status)
    if searchedInstead || !offersSearch { buttons.removeAll { $0 == .searchInstead } }
    self.rows = rows.filter { !$0.text.isEmpty }
    self.buttons = buttons
  }

  private static func rows(_ edit: TripEditModel) -> [Row] {
    switch edit.state {
    case .failed:
      return [Row(text: edit.summary.isEmpty ? TripEditCopy.failedFallback : edit.summary, role: .body)]
    case .notFound:
      return places(edit.unresolved) + [Row(text: TripEditCopy.nothingChanged, role: .body), Row(text: edit.summary, role: .body)]
    case .unchanged:
      return [Row(text: edit.summary, role: .body)]
    case .applied:
      var rows = [Row(text: edit.tripTitle ?? "", role: .body), Row(text: edit.summary, role: .body)]
      rows += list(TripEditCopy.added, edit.added.map(TripEditCopy.stopLine))
      rows += list(TripEditCopy.changed, edit.changed.map(TripEditCopy.stopLine))
      if !edit.unresolved.isEmpty {
        rows += [Row(text: TripEditCopy.couldntFind, role: .heading)] + places(edit.unresolved)
        rows.append(Row(text: TripEditCopy.notAddedNote, role: .note))
      }
      return rows
    }
  }

  private static func places(_ unresolved: [Loci_Chat_UnresolvedPlace]) -> [Row] {
    unresolved.map { Row(text: TripEditCopy.unresolvedLine($0), role: .item) }
  }

  private static func list(_ heading: String, _ items: [String]) -> [Row] {
    guard !items.isEmpty else { return [] }
    return [Row(text: heading, role: .heading)] + items.map { Row(text: $0, role: .item) }
  }

  private static func undoRows(_ status: TripEditUndo.Status, isFix: Bool) -> [Row] {
    switch status {
    case .idle: []
    case .undoing: [Row(text: TripEditCopy.undoing, role: .note)]
    case .undone: [Row(text: TripEditCopy.undone, role: .note)]
    case .stale: [Row(text: isFix ? TripEditCopy.fixUndoStale : TripEditCopy.undoStale, role: .note)]
    case .failed: [Row(text: TripEditCopy.undoFailed, role: .alert)]
    }
  }

  private static func buttons(_ edit: TripEditModel, status: TripEditUndo.Status) -> [Button] {
    switch edit.state {
    case .failed: return [.searchInstead]
    case .notFound: return [.searchInstead, .openTrip]
    case .unchanged: return [.openTrip, .searchInstead]
    case .applied:
      if status == .undone || status == .stale { return [.openTrip] }
      let offersUndo = edit.canUndo && (status == .idle || status == .failed)
      return offersUndo ? [.openTrip, .undo, .searchInstead] : [.openTrip, .searchInstead]
    }
  }
}

/// The edited-trip card: what an AI edit did to a trip, where it was typed.
/// The app never navigates on an edit; Open trip is the traveller's choice.
struct TripEditCardView: View {
  let edit: TripEditModel
  let searchedInstead: Bool
  let undo: TripEditUndo
  /// Nil where search is not offered (Ask Loci).
  let onSearchInstead: (() -> Void)?
  let onOpenTrip: (String) -> Void

  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  init(
    edit: TripEditModel,
    searchedInstead: Bool = false,
    undo: TripEditUndo = .shared,
    onSearchInstead: (() -> Void)? = nil,
    onOpenTrip: @escaping (String) -> Void
  ) {
    self.edit = edit
    self.searchedInstead = searchedInstead
    self.undo = undo
    self.onSearchInstead = onSearchInstead
    self.onOpenTrip = onOpenTrip
  }

  private var status: TripEditUndo.Status { undo.status(edit.key) }

  var body: some View {
    let layout = TripEditCardLayout(edit, undo: status, searchedInstead: searchedInstead, offersSearch: onSearchInstead != nil)
    MuseBubble(role: .agent) {
      VStack(alignment: .leading, spacing: 12) {
        if let title = layout.title {
          Text(verbatim: title).font(.museName).accessibilityAddTraits(.isHeader)
        }
        VStack(alignment: .leading, spacing: 4) {
          ForEach(layout.rows.enumerated(), id: \.offset) { _, row in line(row) }
        }
        if !layout.buttons.isEmpty {
          // Three pills overflow a bubble on smaller phones: stack them when they do not fit.
          ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { ForEach(layout.buttons, id: \.self) { action($0) } }
            VStack(alignment: .leading, spacing: 8) { ForEach(layout.buttons, id: \.self) { action($0) } }
          }
        }
      }
      .animation(reduceMotion ? nil : .snappy, value: layout)
    }
    .sensoryFeedback(trigger: status) { _, new in
      switch new {
      case .undone: .success
      case .stale, .failed: .warning
      case .idle, .undoing: nil
      }
    }
  }

  @ViewBuilder private func line(_ row: TripEditCardLayout.Row) -> some View {
    switch row.role {
    case .body:
      Text(verbatim: row.text)
    case .heading:
      Text(verbatim: row.text)
        .font(.lociCaption(13).weight(.semibold))
        .foregroundStyle(Color.museTextSecondary)
        .padding(.top, 8)
        .accessibilityAddTraits(.isHeader)
    case .item:
      Text(verbatim: row.text).font(.lociBody(15))
    case .note:
      Text(verbatim: row.text)
        .font(.lociCaption(13))
        .foregroundStyle(Color.museTextSecondary)
        .padding(.top, 4)
    case .alert:
      Label {
        Text(verbatim: row.text)
      } icon: {
        Image(systemName: "exclamationmark.circle")
      }
      .font(.lociCaption(13))
      .foregroundStyle(Color.lociDestructive)
      .padding(.top, 4)
    }
  }

  @ViewBuilder private func action(_ button: TripEditCardLayout.Button) -> some View {
    switch button {
    case .openTrip:
      Button(TripEditCopy.openTrip) { onOpenTrip(edit.tripID) }.buttonStyle(MusePillButtonStyle())
    case .undo:
      Button(TripEditCopy.undo) { Task { await undo.undo(edit) } }.buttonStyle(MusePillButtonStyle())
    case .searchInstead:
      Button(TripEditCopy.searchInsteadAction) { onSearchInstead?() }.buttonStyle(MusePillButtonStyle())
    }
  }
}
