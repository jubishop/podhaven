// Copyright Justin Bishop, 2026

public import FactoryKit
public import Foundation
public import PodHavenData
import PodHavenKit
public import Testing

extension Container {
  public var fakeNetworkPathMonitor: Factory<FakeNetworkPathMonitor> {
    Factory(self) { FakeNetworkPathMonitor() }.scope(.cached)
  }
}

public struct FakeNetworkPath: NetworkPathDescribing, CustomTestStringConvertible {
  public let isSatisfied: Bool
  public let isConstrained: Bool
  public let isUltraConstrained: Bool
  public let isExpensive: Bool

  public init(
    isSatisfied: Bool = true,
    isConstrained: Bool = false,
    isUltraConstrained: Bool = false,
    isExpensive: Bool = false
  ) {
    self.isSatisfied = isSatisfied
    self.isConstrained = isConstrained
    self.isUltraConstrained = isUltraConstrained
    self.isExpensive = isExpensive
  }

  public var testDescription: String {
    "satisfied: \(isSatisfied), constrained: \(isConstrained), ultraConstrained: \(isUltraConstrained), expensive: \(isExpensive)"
  }
}

// Like NWPathMonitor, delivers an initial path on the monitor's queue after
// start unless a test withholds it.
public final class FakeNetworkPathMonitor: NetworkPathMonitoring {
  private struct State: Sendable {
    var initialPath: FakeNetworkPath? = FakeNetworkPath()
    var pathUpdateHandler: (@Sendable (any NetworkPathDescribing) -> Void)?
  }

  private let state = ThreadSafe(State())
  private let started = AsyncLatch<Void>()

  public func start(
    queue: DispatchQueue,
    pathUpdateHandler: @escaping @Sendable (any NetworkPathDescribing) -> Void
  ) {
    let initialPath = state { state in
      state.pathUpdateHandler = pathUpdateHandler
      return state.initialPath
    }
    started.open()
    guard let initialPath else { return }

    queue.async { pathUpdateHandler(initialPath) }
  }

  // MARK: - Test Helpers

  public func withholdInitialPath() {
    state { $0.initialPath = nil }
  }

  public func waitForStart() async throws {
    try await started.wait()
  }

  public func update(_ path: FakeNetworkPath) {
    guard let pathUpdateHandler = state({ $0.pathUpdateHandler }) else {
      Issue.record("Network path updated before the monitor started")
      return
    }

    pathUpdateHandler(path)
  }
}
