import SwiftUI
import UIKit

/// A finger held still on the map for half a second: the point under it.
///
/// UIKit's long press, not SwiftUI's. `LongPressGesture` sequenced before a
/// drag hands back no drag at all when the finger never moves, so the one
/// case that matters, a still hold, would carry no location. This one reports
/// where the finger is the moment the hold is recognised, the way Maps drops a
/// pin, and gives up if the finger wanders off into a pan.
struct MapHoldGesture: UIGestureRecognizerRepresentable {
  var isEnabled: Bool
  var onHold: (CGPoint) -> Void

  func makeCoordinator(converter _: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

  func makeUIGestureRecognizer(context: Context) -> UILongPressGestureRecognizer {
    let recognizer = UILongPressGestureRecognizer()
    recognizer.minimumPressDuration = 0.5
    recognizer.allowableMovement = LiveDayMap.holdSlop
    recognizer.delegate = context.coordinator
    recognizer.isEnabled = isEnabled
    return recognizer
  }

  func updateUIGestureRecognizer(_ recognizer: UILongPressGestureRecognizer, context _: Context) {
    recognizer.isEnabled = isEnabled
  }

  func handleUIGestureRecognizerAction(_ recognizer: UILongPressGestureRecognizer, context: Context) {
    guard recognizer.state == .began else { return }
    onHold(context.converter.localLocation)
  }

  /// Lets the map keep its own pans and pinches while the hold is watched.
  final class Coordinator: NSObject, UIGestureRecognizerDelegate {
    func gestureRecognizer(_: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith _: UIGestureRecognizer) -> Bool { true }
  }
}
