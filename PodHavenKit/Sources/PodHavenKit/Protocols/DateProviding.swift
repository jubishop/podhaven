// Copyright Justin Bishop, 2026

public import Foundation

public protocol DateProviding: Sendable {
  var now: Date { get }
}
