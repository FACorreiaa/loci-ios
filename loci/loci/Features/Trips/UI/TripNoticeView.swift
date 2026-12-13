import SwiftUI

/// What a trip turn's notice offers (design section 2, Errors). Pure, so the
/// notice is tested without rendering.
nonisolated struct TripNoticeLayout: Equatable, Sendable {
  enum Button: Equatable, Sendable { case tryAgain, searchInstead, plans }

  let message: String
  let buttons: [Button]

  /// The edit limit always links the plans, Pro or not (owner decision).
  init(_ notice: TripTurn.Notice, offersSearch: Bool) {
    switch notice {
    case .editLimit(let text):
      message = text
      buttons = offersSearch ? [.searchInstead, .plans] : [.plans]
    case .searchLimit(let text):
      // Try again and Search instead would hit the same limit.
      message = text
      buttons = [.plans]
    case .inFlight(let text), .dropped(let text), .failed(let text):
      message = text
      buttons = [.tryAgain]
    }
  }
}

/// A trip turn that did not answer: the edit limit, a busy session, a dropped
/// stream or a failed pick. Try again re-sends the same request id.
struct TripNoticeView: View {
  let notice: TripTurn.Notice
  let onRetry: () -> Void
  /// Nil where search is not offered (Ask Loci).
  let onSearchInstead: (() -> Void)?

  init(notice: TripTurn.Notice, onRetry: @escaping () -> Void, onSearchInstead: (() -> Void)?) {
    self.notice = notice
    self.onRetry = onRetry
    self.onSearchInstead = onSearchInstead
  }

  var body: some View {
    let layout = TripNoticeLayout(notice, offersSearch: onSearchInstead != nil)
    MuseBubble(role: .agent) {
      VStack(alignment: .leading, spacing: 10) {
        Text(verbatim: layout.message)
        ViewThatFits(in: .horizontal) {
          HStack(spacing: 8) { ForEach(layout.buttons, id: \.self) { action($0) } }
          VStack(alignment: .leading, spacing: 8) { ForEach(layout.buttons, id: \.self) { action($0) } }
        }
      }
    }
  }

  @ViewBuilder private func action(_ button: TripNoticeLayout.Button) -> some View {
    switch button {
    case .tryAgain:
      Button(TripEditCopy.tryAgain, action: onRetry).buttonStyle(MusePillButtonStyle())
    case .searchInstead:
      Button(TripEditCopy.searchInsteadAction) { onSearchInstead?() }.buttonStyle(MusePillButtonStyle())
    case .plans:
      Link(TripEditCopy.seeProPlans, destination: ProGate.pricingURL).buttonStyle(MusePillButtonStyle())
    }
  }
}
