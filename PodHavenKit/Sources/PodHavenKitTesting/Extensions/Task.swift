// Copyright Justin Bishop, 2026

import Foundation

extension Task {
  // Once the awaiting task is cancelled, as a time limit does, this cancels
  // the task and throws without waiting for it, even if it ignores
  // cancellation, so a hung task can't keep its test from returning.
  @discardableResult
  public func valueUnlessCancelled() async throws -> Success {
    let (results, continuation) = AsyncStream.makeStream(of: Result<Success, Failure>.self)
    Task<Void, Never> {
      continuation.yield(await self.result)
      continuation.finish()
    }
    for await result in results { return try result.get() }
    cancel()
    throw _Concurrency.CancellationError()
  }
}
