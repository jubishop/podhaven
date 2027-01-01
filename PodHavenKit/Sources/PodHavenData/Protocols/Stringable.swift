// Copyright Justin Bishop, 2025

import Foundation

public protocol Stringable: Hashable {
  var toString: String { get }
}
