// Copyright Justin Bishop, 2027

#if canImport(UIKit)
import FactoryKit
import Foundation
import PodHavenKit
import UIKit

extension Container {
  var fakeArtworkLoader: Factory<FakeArtworkLoader> {
    Factory(self) { FakeArtworkLoader() }.scope(.cached)
  }
}

// Stands in for the app, which loads the artwork that playback, the podcast page, and notifications
// ask for.
final class FakeArtworkLoader: Sendable {
  typealias Handler = @Sendable () async throws -> UIImage

  private let handlers = ThreadSafe<[URL: Handler]>([:])

  func load(_ url: URL) async throws -> UIImage {
    guard let handler = handlers[url] else { throw URLError(.fileDoesNotExist) }
    return try await handler()
  }

  func respond(to url: URL, with handler: @escaping Handler) { handlers[url] = handler }

  func clearHandler(for url: URL) { handlers { $0[url] = nil } }
}
#endif
