// Copyright Justin Bishop, 2026

public import Foundation
public import Network

extension NWPath: NetworkPathDescribing {
  public var isSatisfied: Bool { status == .satisfied }
}

extension NWPathMonitor: NetworkPathMonitoring {
  public func start(
    queue: DispatchQueue,
    pathUpdateHandler: @escaping @Sendable (any NetworkPathDescribing) -> Void
  ) {
    self.pathUpdateHandler = { pathUpdateHandler($0) }
    start(queue: queue)
  }
}
