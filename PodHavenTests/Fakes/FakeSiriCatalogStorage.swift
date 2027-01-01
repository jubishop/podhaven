// Copyright Justin Bishop, 2026

import Foundation
import PodHavenKit

@testable import PodHaven

// Holds the first staged catalog write until `release()` to model slow storage
// during an off-writer publication.
final class FakeSiriCatalogStorage: Sendable {
  let catalogWriteHeld = AsyncLatch<Void>()
  let completedCatalogWrites = ThreadSafe(0)
  let mainThreadCatalogWrites = ThreadSafe(0)
  private let released = AsyncLatch<Void>()

  func catalogFile(at url: URL) -> SiriCatalogFile {
    SiriCatalogFile(url: url, replaceContents: replace, stageContents: stage)
  }

  func release() {
    released.open()
  }

  private func replace(_ data: Data, at url: URL) throws {
    if !data.isEmpty { countMainThreadWrite() }
    try write(data, to: url)
  }

  private func stage(_ data: Data, at url: URL) async throws {
    countMainThreadWrite()
    if !catalogWriteHeld.isOpen {
      catalogWriteHeld.open()
      try await released.wait()
    }
    try write(data, to: url)
  }

  private func write(_ data: Data, to url: URL) throws {
    try data.write(to: url, options: .atomic)
    if !data.isEmpty { completedCatalogWrites { $0 += 1 } }
  }

  // `Thread.isMainThread` is unavailable from async code.
  private func countMainThreadWrite() {
    if Thread.isMainThread { mainThreadCatalogWrites { $0 += 1 } }
  }
}
