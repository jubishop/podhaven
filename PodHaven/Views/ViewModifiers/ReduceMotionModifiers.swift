// Copyright Justin Bishop, 2026

import SwiftUI

private struct MotionAnimationModifier<Value: Equatable>: ViewModifier {
  @Environment(\.accessibilityReduceMotion) private var accessibilityReduceMotion

  let animation: Animation?
  let value: Value

  func body(content: Content) -> some View {
    content.animation(accessibilityReduceMotion ? nil : animation, value: value)
  }
}

private struct MotionTransitionModifier<T: Transition>: ViewModifier {
  @Environment(\.accessibilityReduceMotion) private var accessibilityReduceMotion

  let transition: T

  func body(content: Content) -> some View {
    content.transition(
      accessibilityReduceMotion ? AnyTransition(.opacity) : AnyTransition(transition)
    )
  }
}

extension View {
  func motionAnimation<V: Equatable>(_ animation: Animation?, value: V) -> some View {
    modifier(MotionAnimationModifier(animation: animation, value: value))
  }

  func motionTransition(_ transition: some Transition) -> some View {
    modifier(MotionTransitionModifier(transition: transition))
  }
}
