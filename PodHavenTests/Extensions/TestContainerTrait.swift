// Copyright Justin Bishop, 2027

import FactoryKit
import PodHavenKitTesting
import Testing
import UIKit

@testable import PodHaven

private final class SelectionDelegate: NSObject, UITextSelectionDisplayInteractionDelegate {}

// The first text selection that UIKit lays out in a process starts a Writing Tools task that
// never ends, so lay one out before any test has a container for that task to hold. UIKit skips
// the selection of a field with no size.
private let writingToolsStart = Task { @MainActor in
  let field = UITextField(frame: CGRect(x: 0, y: 0, width: 100, height: 40))
  let delegate = SelectionDelegate()
  let selection = UITextSelectionDisplayInteraction(textInput: field, delegate: delegate)
  field.addInteraction(selection)
  selection.layoutManagedSubviews()
}

extension SuiteTrait where Self == TestContainerTrait {
  // When a test ends, the system expires its background tasks, its long-lived tasks are
  // cancelled, and its time ends, so no sleep outlasts it.
  static var container: Self {
    Self(
      prepare: { try await writingToolsStart.valueUnlessCancelled() },
      endServices: {
        (Container.shared.uiApplication() as? FakeApplication)?.expireAllTasks()
        Container.shared.longLivedTasks.reset(.scope)
        (Container.shared.sleeper() as? FakeSleeper)?.end()
      }
    )
  }
}
