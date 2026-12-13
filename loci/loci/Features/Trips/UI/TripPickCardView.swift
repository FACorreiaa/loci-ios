import LociConnectProto
import SwiftUI

/// "Which trip do you mean?": the trips an edit could be for. A tap re-sends
/// the same words with that trip. The rows follow the controller alone, so a
/// pick that failed (the trip was deleted) frees them again (ruling 6).
struct TripPickCardView: View {
  let title: String
  let candidates: [Loci_Chat_TripCandidate]
  let pickedTripID: String?
  let isBusy: Bool
  let onPick: (String) -> Void

  init(title: String, candidates: [Loci_Chat_TripCandidate], pickedTripID: String?, isBusy: Bool, onPick: @escaping (String) -> Void) {
    self.title = title
    self.candidates = candidates
    self.pickedTripID = pickedTripID
    self.isBusy = isBusy
    self.onPick = onPick
  }

  /// "You picked Lisbon."; nil before a pick, or when the picked trip is not listed.
  nonisolated static func pickedLine(_ candidates: [Loci_Chat_TripCandidate], pickedTripID: String?) -> String? {
    guard let pickedTripID, let picked = candidates.first(where: { $0.tripID == pickedTripID }) else { return nil }
    return TripEditCopy.picked(picked.title)
  }

  nonisolated static func rowsDisabled(isBusy: Bool, pickedTripID: String?) -> Bool { isBusy || pickedTripID != nil }

  var body: some View {
    MuseBubble(role: .agent) {
      VStack(alignment: .leading, spacing: 10) {
        Text(verbatim: title).accessibilityAddTraits(.isHeader)
        ForEach(candidates, id: \.tripID) { candidate in
          Button { onPick(candidate.tripID) } label: { row(candidate) }
            .buttonStyle(MusePillButtonStyle())
            .accessibilityAddTraits(candidate.tripID == pickedTripID ? .isSelected : [])
        }
        .disabled(Self.rowsDisabled(isBusy: isBusy, pickedTripID: pickedTripID))
        if let line = Self.pickedLine(candidates, pickedTripID: pickedTripID) {
          Text(verbatim: line).font(.lociCaption(13)).foregroundStyle(Color.museTextSecondary)
        }
      }
    }
    .sensoryFeedback(.selection, trigger: pickedTripID) { _, new in new != nil }
  }

  private func row(_ candidate: Loci_Chat_TripCandidate) -> some View {
    HStack(spacing: 8) {
      VStack(alignment: .leading, spacing: 2) {
        Text(verbatim: candidate.title)
        Text(verbatim: TripEditCopy.candidateLine(candidate))
          .font(.lociCaption(12))
          .foregroundStyle(Color.museTextSecondary)
      }
      if candidate.tripID == pickedTripID {
        Image(systemName: "checkmark").font(.lociCaption(13).weight(.semibold)).accessibilityHidden(true)
      }
    }
    .multilineTextAlignment(.leading)
    .padding(.vertical, 6)
  }
}
