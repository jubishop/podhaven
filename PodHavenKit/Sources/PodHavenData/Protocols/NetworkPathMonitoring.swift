// Copyright Justin Bishop, 2026

public import Foundation

public protocol NetworkPathDescribing: Sendable {
  var isSatisfied: Bool { get }
  var isConstrained: Bool { get }
  var isUltraConstrained: Bool { get }
  var isExpensive: Bool { get }
}

public protocol NetworkPathMonitoring: Sendable {
  func start(
    queue: DispatchQueue,
    pathUpdateHandler: @escaping @Sendable (any NetworkPathDescribing) -> Void
  )
}
