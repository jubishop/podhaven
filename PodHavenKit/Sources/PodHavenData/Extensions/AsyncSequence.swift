// Copyright Justin Bishop, 2025

import Foundation
import PodHavenKit

extension AsyncSequence {
  public func get() async throws -> Element {
    for try await value in self { return value }
    try Task.checkCancellation()
    Assert.fatal("Sequence ended without yielding a value")
  }
}
