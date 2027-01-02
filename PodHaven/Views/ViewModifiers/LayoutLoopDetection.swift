// Copyright Justin Bishop, 2026

import FactoryKit
import Foundation
import Logging
import PodHavenData
import PodHavenKit
import SwiftUI

// A layout feedback loop re-runs layout without the main run loop turning. A view whose
// geometry keeps changing before the turn ends therefore marks the loop, and the geometries
// it cycles through show what drives it.
@MainActor
final class LayoutLoopDetector {
  enum Role: String {
    case root
    case destination
  }

  struct Geometry: Equatable {
    let size: CGSize
    let safeAreaInsets: EdgeInsets

    var summary: String {
      let insets = [
        safeAreaInsets.top, safeAreaInsets.leading, safeAreaInsets.bottom, safeAreaInsets.trailing,
      ]
      let formatted = insets.map { Self.format($0) }.joined(separator: ",")
      return "\(Self.format(size.width))x\(Self.format(size.height)) safe(\(formatted))"
    }

    private static func format(_ value: CGFloat) -> String {
      Double(value)
        .formatted(
          .number.grouping(.never).precision(.fractionLength(0...1))
            .locale(Locale(identifier: "en_US_POSIX"))
        )
    }
  }

  private enum Turn {
    case idle
    case counting(changes: Int, startUptime: TimeInterval, recent: [Geometry])
    case looping(
      changes: Int,
      startUptime: TimeInterval,
      recent: [Geometry],
      context: Logger.Metadata
    )
  }

  // Ordinary layout changes a view's geometry a few times per turn at most.
  static let changeThreshold = 20
  private static let retainedGeometries = 4

  private static let log = Log.as(LogSubsystem.App.navigation)

  private var turn = Turn.idle

  func record(_ geometry: Geometry, context: () -> Logger.Metadata) {
    switch turn {
    case .idle:
      Task { self.endTurn() }
      turn = .counting(
        changes: 1,
        startUptime: ProcessInfo.processInfo.systemUptime,
        recent: [geometry]
      )
    case .counting(let changes, let startUptime, let recent):
      let total = changes + 1
      let recent = Self.appending(geometry, to: recent)
      guard total >= Self.changeThreshold else {
        turn = .counting(changes: total, startUptime: startUptime, recent: recent)
        return
      }
      let context = context()
      turn = .looping(changes: total, startUptime: startUptime, recent: recent, context: context)
      Self.log.error(
        "Layout feedback loop detected",
        metadata: Self.metadata(changes: total, startUptime: startUptime, recent: recent)
          .merging(context) { _, new in new }
      )
    case .looping(let changes, let startUptime, let recent, let context):
      turn = .looping(
        changes: changes + 1,
        startUptime: startUptime,
        recent: Self.appending(geometry, to: recent),
        context: context
      )
    }
  }

  private func endTurn() {
    let ended = turn
    turn = .idle
    guard case .looping(let changes, let startUptime, let recent, let context) = ended else {
      return
    }
    Self.log.warning(
      "Layout feedback loop ended",
      metadata: Self.metadata(changes: changes, startUptime: startUptime, recent: recent)
        .merging(context) { _, new in new }
    )
  }

  private static func appending(_ geometry: Geometry, to recent: [Geometry]) -> [Geometry] {
    Array((recent.filter { $0 != geometry } + [geometry]).suffix(retainedGeometries))
  }

  private static func metadata(
    changes: Int,
    startUptime: TimeInterval,
    recent: [Geometry]
  ) -> Logger.Metadata {
    [
      "layoutLoop.changes": .stringConvertible(changes),
      "layoutLoop.elapsedMs": .stringConvertible(
        Int((ProcessInfo.processInfo.systemUptime - startUptime) * 1_000)
      ),
      "layoutLoop.geometries": .string(recent.map(\.summary).joined(separator: " | ")),
    ]
  }
}

private struct LayoutLoopDetection: ViewModifier {
  @DynamicInjected(\.navigation) private var navigation

  let role: LayoutLoopDetector.Role
  let stackDepth: @MainActor () -> Int

  @State private var detector = LayoutLoopDetector()

  func body(content: Content) -> some View {
    content
      .onGeometryChange(for: LayoutLoopDetector.Geometry.self) { proxy in
        LayoutLoopDetector.Geometry(size: proxy.size, safeAreaInsets: proxy.safeAreaInsets)
      } action: { geometry in
        detector.record(geometry) {
          [
            "layoutLoop.role": .string(role.rawValue),
            "layoutLoop.tab": .string("\(navigation.currentTab)"),
            "layoutLoop.stackDepth": .stringConvertible(stackDepth()),
          ]
        }
      }
  }
}

extension View {
  func layoutLoopDetection(
    role: LayoutLoopDetector.Role,
    stackDepth: @escaping @MainActor () -> Int
  ) -> some View {
    modifier(LayoutLoopDetection(role: role, stackDepth: stackDepth))
  }
}
