import SwiftUI

/// The finish stamp's words alone, for a page that holds only the three facts.
struct TripStampLine: View {
  private let text: String
  private let onHero: Bool

  /// `onHero` is for a line on a hero's dark fill.
  init(text: String, onHero: Bool = false) {
    self.text = text
    self.onHero = onHero
  }

  var body: some View {
    Text(text)
      .font(.lociCoord(10))
      .textCase(.uppercase)
      .tracking(1.2)
      .foregroundStyle(onHero ? LociTheme.stampInk.opacity(0.75) : Color.lociMutedInk)
      .fixedSize(horizontal: false, vertical: true)
      .accessibilityIdentifier("trip-stamp")
  }
}
