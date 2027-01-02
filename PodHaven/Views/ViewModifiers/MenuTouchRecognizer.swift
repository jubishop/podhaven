// Copyright Justin Bishop, 2026

import FactoryKit
import PodHavenData
import UIKit

// Ends editing when the keyboard hides during a touch, or just after one, as it does under the
// context menu that the touch opens. It never recognizes, so taps, swipes, scrolling, and the menu
// work as they do without it.
final class MenuTouchRecognizer: UIGestureRecognizer, UIGestureRecognizerDelegate {
  @DynamicInjected(\.notifications) private var notifications
  @DynamicInjected(\.sleeper) private var sleeper
  @DynamicInjected(\.uiApplication) private var uiApplication

  // A finger that lifts as its press completes opens the menu just after its touch ends.
  static let menuDelay = Duration.seconds(1)

  private var keyboardWatch: Task<Void, Never>?

  init() {
    super.init(target: nil, action: nil)
    cancelsTouchesInView = false
    delaysTouchesEnded = false
    delegate = self
  }

  override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
    super.touchesBegan(touches, with: event)
    keyboardWatch?.cancel()
    let keyboardHides = notifications(UIResponder.keyboardWillHideNotification)
    keyboardWatch = Task { [uiApplication] in
      for await _ in keyboardHides {
        guard !Task.isCancelled else { return }
        uiApplication.endEditing()
        return
      }
    }
  }

  override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
    super.touchesEnded(touches, with: event)
    state = .failed
  }

  override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
    super.touchesCancelled(touches, with: event)
    state = .failed
  }

  // UIKit calls this once each touch is over.
  override func reset() {
    super.reset()
    Task { [keyboardWatch, sleeper] in
      try? await sleeper.sleep(for: Self.menuDelay)
      keyboardWatch?.cancel()
    }
  }

  func gestureRecognizer(
    _ gestureRecognizer: UIGestureRecognizer,
    shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
  ) -> Bool { true }
}
