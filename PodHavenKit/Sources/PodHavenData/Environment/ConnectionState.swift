// Copyright Justin Bishop, 2025

public import FactoryKit
import Foundation
import Network

extension Container {
  public var connectionState: Factory<ConnectionState> {
    Factory(self) { ConnectionState() }.scope(.cached)
  }

  public var networkPathMonitor: Factory<any NetworkPathMonitoring> {
    Factory(self) { NWPathMonitor() }
  }
}

public struct ConnectionState: Sendable {
  public struct Path: Sendable {
    public let isSatisfied: Bool
    public let isConstrained: Bool
    public let isExpensive: Bool
  }

  private let monitor: any NetworkPathMonitoring
  private let latestPath = AsyncLatch<Path>()

  fileprivate init() {
    monitor = Container.shared.networkPathMonitor()
    monitor.start(queue: DispatchQueue(label: "podhaven.connection.state")) {
      [latestPath] path in
      latestPath.close()
      latestPath.open(
        Path(
          isSatisfied: path.isSatisfied,
          isConstrained: path.isConstrained || path.isUltraConstrained,
          isExpensive: path.isExpensive
        )
      )
    }
  }

  // The path is unknown until the monitor's first update.
  public func currentPath() async throws -> Path {
    try await latestPath.wait()
  }
}
