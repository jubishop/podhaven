// Copyright Justin Bishop, 2026

import ObjectiveC
import Testing
import UIKit

@testable import PodHaven

@MainActor
@Suite("of UIView animations tests")
struct UIViewAnimationsTests {
  // UIKit moves a sheet for the keyboard inside this private method, which turns animations back on
  // for as long as its block runs.
  private let performWithAnimation = NSSelectorFromString("_performWithAnimation:")

  @Test("UIKit can't turn animations back on")
  func uiKitCannotTurnAnimationsBackOn() throws {
    let selector = #selector(UIView.setAnimationsEnabled)
    let setter = unsafe try #require(class_getClassMethod(UIView.self, selector))
    let original = unsafe method_getImplementation(setter)
    defer {
      unsafe method_setImplementation(setter, original)
      UIView.setAnimationsEnabled(true)
    }
    #expect(enabledInsideUIKitsOwnAnimation() == true)

    UIView.turnAnimationsOff()

    #expect(!UIView.areAnimationsEnabled)
    #expect(enabledInsideUIKitsOwnAnimation() == false)
    #expect(!UIView.areAnimationsEnabled)
  }

  // Whether animations are on as UIKit runs its block, or nil if it never does.
  private func enabledInsideUIKitsOwnAnimation() -> Bool? {
    guard UIView.responds(to: performWithAnimation) else { return nil }
    var enabled: Bool?
    let block: @convention(block) () -> Void = { enabled = UIView.areAnimationsEnabled }
    _ = unsafe UIView.perform(performWithAnimation, with: block)
    return enabled
  }
}
