// Copyright Justin Bishop, 2025

import FactoryKit
import Foundation
import Nuke
import PodHavenKit
import PodHavenKitTesting
import SwiftUI

@testable import PodHaven

extension Container {
  var fakeDataLoader: Factory<FakeDataLoader> {
    Factory(self) { FakeDataLoader() }.scope(.cached)
  }
}

struct FakeDataLoader: DataLoading {
  typealias DataHandler = @Sendable (URL) async throws -> Data

  let loadedURLs = ThreadSafe<Set<URL>>([])

  private let fakeHandlers = ThreadSafe<[URL: DataHandler]>([:])

  // MARK: - DataLoading

  func loadData(
    with request: URLRequest,
    didReceiveData: @escaping @Sendable (Data, URLResponse) -> Void,
    completion: @escaping @Sendable ((any Error)?) -> Void
  ) -> any Cancellable {
    guard let url = request.url else {
      completion(URLError(.badURL))
      return TaskCancellable(task: Task {})
    }
    loadedURLs { set in set.insert(url) }

    let handler = fakeHandlers[url]

    let task = Task {
      guard let handler else {
        completion(URLError(.fileDoesNotExist))
        return
      }
      do {
        let data = try await handler(url)
        try Task.checkCancellation()
        didReceiveData(data, URL.response(url))
        completion(nil)
      } catch {
        completion(error)
      }
    }

    return TaskCancellable(task: task)
  }

  private struct TaskCancellable: Cancellable {
    let task: Task<Void, Never>
    func cancel() { task.cancel() }
  }

  // MARK: - Test Helpers

  func respond(to url: URL, with handler: @escaping DataHandler) {
    fakeHandlers[url] = handler
  }

  func respond(to url: URL, data: Data) {
    respond(to: url) { url in data }
  }

  func respond(to url: URL, error: any Error) {
    respond(to: url) { _ in throw error }
  }

  static func create(_ url: URL) -> UIImage {
    createSolidColor(expectedColor(for: url))
  }

  static func createSolidColor(_ color: UIColor) -> UIImage {
    let size = CGSize(width: 100, height: 100)
    return UIGraphicsImageRenderer(size: size)
      .image { context in
        color.setFill()
        context.fill(CGRect(origin: .zero, size: size))
      }
  }

  static func expectedColor(for url: URL) -> UIColor {
    let hash = abs(url.absoluteString.hashValue)
    return UIColor(
      red: CGFloat((hash >> 16) & 0xFF) / 255.0,
      green: CGFloat((hash >> 8) & 0xFF) / 255.0,
      blue: CGFloat(hash & 0xFF) / 255.0,
      alpha: 1.0
    )
  }
}
