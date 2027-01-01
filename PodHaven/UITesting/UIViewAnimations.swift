// Copyright Justin Bishop, 2026

#if DEBUG
import ObjectiveC
import PodHavenKit
import UIKit

extension UIView {
  // Turns UIKit's animations off until the app quits, by having UIKit ignore every later call to
  // the switch too. Otherwise it turns them back on while it moves a sheet for the keyboard.
  static func turnAnimationsOff() {
    setAnimationsEnabled(false)
    let selector = #selector(setAnimationsEnabled)
    guard let setter = unsafe class_getClassMethod(UIView.self, selector) else {
      Assert.fatal("UIKit has no switch for its animations")
    }
    let ignore: @convention(block) (AnyObject, Bool) -> Void = { _, _ in }
    unsafe method_setImplementation(setter, imp_implementationWithBlock(ignore))
  }
}
#endif
