// Copyright Justin Bishop, 2026

public import FactoryKit
public import Foundation
public import PodHavenKit

extension Container {
  public var fakeDate: Factory<FakeDate> {
    Factory(self) { FakeDate() }.scope(.cached)
  }
}

public final class FakeDate: DateProviding, Sendable {
  private enum Mode: Sendable {
    case passthrough
    case manual(Date)
  }

  private let mode = ThreadSafe<Mode>(.passthrough)

  public init() {}

  public var now: Date {
    mode { current in
      switch current {
      case .passthrough:
        return Date()
      case .manual(let date):
        return date
      }
    }
  }

  public func freeze(at date: Date = Date()) {
    mode { current in
      current = .manual(date)
    }
  }
}
