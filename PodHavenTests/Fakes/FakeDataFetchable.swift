// Copyright Justin Bishop, 2025

import FactoryKit
import Foundation
import IdentifiedCollections
import PodHavenKit
import PodHavenKitTesting
import Semaphore
import Testing

@testable import PodHaven

extension Container {
  var fakeCacheManagerSession: Factory<FakeDataFetchable> {
    Factory(self) { .failingUnconfiguredRequests() }.scope(.cached)
  }

  var fakeITunesServiceSession: Factory<FakeDataFetchable> {
    Factory(self) { .failingUnconfiguredRequests() }.scope(.cached)
  }

  var fakePodcastFeedSession: Factory<FakeDataFetchable> {
    Factory(self) { .failingUnconfiguredRequests() }.scope(.cached)
  }

  var fakePublisherTranscriptSession: Factory<FakeDataFetchable> {
    Factory(self) { .failingUnconfiguredRequests() }.scope(.cached)
  }
}

actor FakeDataFetchable: DataFetchable {
  typealias DataHandler = @Sendable (URL) async throws -> (Data, URLResponse)
  typealias RequestHandler = @Sendable (URLRequest) async throws -> (Data, URLResponse)

  @DynamicInjected(\.cacheBackgroundDelegate) private var cacheBackgroundDelegate

  private static let chunkSize = 64 * 1024

  private var defaultHandler: DataHandler
  private var fakeHandlers: [URL: RequestHandler] = [:]
  private(set) var requests: [URL] = []
  private(set) var sentRequests: [URLRequest] = []
  private(set) var cancelledRequests: [URL] = []
  private(set) var activeRequests = 0
  private(set) var maxActiveRequests = 0

  let downloadTasks = ThreadSafe<
    IdentifiedArray<URLSessionDownloadTask.ID, FakeURLSessionDownloadTask>
  >(IdentifiedArray(id: \.taskID))

  // Parks `allCreatedTasks` calls before they list the tasks.
  let allCreatedTasksHold = CallHold()

  init(
    defaultHandler: @escaping DataHandler = { url in
      (url.dataRepresentation, URL.response(url))
    }
  ) {
    self.defaultHandler = defaultHandler
  }

  // A request that no test configured fails the test instead of quietly succeeding.
  static func failingUnconfiguredRequests() -> FakeDataFetchable {
    FakeDataFetchable { url in
      Issue.record("Request to unconfigured URL \(url)")
      throw TestError.unconfiguredRequest(url)
    }
  }

  // MARK: - DataFetchable

  func data(for urlRequest: URLRequest) async throws -> (Data, URLResponse) {
    guard let url = urlRequest.url
    else { Assert.fatal("No URL in URLRequest: \(urlRequest)??") }

    activeRequests += 1
    defer { activeRequests -= 1 }
    maxActiveRequests = max(maxActiveRequests, activeRequests)
    requests.append(url)
    sentRequests.append(urlRequest)

    do {
      if let handler = fakeHandlers[url] {
        return try await handler(urlRequest)
      }
      return try await defaultHandler(url)
    } catch is CancellationError {
      cancelledRequests.append(url)
      throw CancellationError()
    }
  }

  func data(from url: URL) async throws -> (Data, URLResponse) {
    try await data(for: URLRequest(url: url))
  }

  nonisolated func dataTaskEvents(for request: URLRequest)
    -> AsyncThrowingStream<DataTaskEvent, any Error>
  {
    let (events, continuation) = AsyncThrowingStream.makeStream(of: DataTaskEvent.self)
    let task = Task {
      do {
        let (data, response) = try await data(for: request)
        continuation.yield(.response(response))
        var start = data.startIndex
        while start < data.endIndex {
          let end =
            data.index(start, offsetBy: Self.chunkSize, limitedBy: data.endIndex) ?? data.endIndex
          continuation.yield(.data(data[start..<end]))
          start = end
        }
        continuation.finish()
      } catch {
        continuation.finish(throwing: error)
      }
    }
    continuation.onTermination = { _ in task.cancel() }
    return events
  }

  var allCreatedTasks: IdentifiedArray<URLSessionDownloadTask.ID, any DownloadingTask> {
    get async {
      await allCreatedTasksHold.park()
      return IdentifiedArray(
        uniqueElements: downloadTasks().map { $0 as any DownloadingTask },
        id: \.taskID
      )
    }
  }

  nonisolated func createDownloadTask(with request: URLRequest, taskDescription: String)
    -> any DownloadingTask
  {
    let downloadTask = FakeURLSessionDownloadTask(
      taskDescription: taskDescription,
      originalRequest: request
    )
    downloadTasks { $0.append(downloadTask) }
    return downloadTask
  }

  // MARK: - Test Helpers

  func setDefaultHandler(_ handler: @escaping DataHandler) {
    defaultHandler = handler
  }

  func clearCustomHandler(for url: URL) {
    fakeHandlers.removeValue(forKey: url)
  }

  func respond(to url: URL, with handler: @escaping DataHandler) {
    fakeHandlers[url] = { _ in try await handler(url) }
  }

  func respond(toRequestsFor url: URL, with handler: @escaping RequestHandler) {
    fakeHandlers[url] = handler
  }

  func respond(to url: URL, data: Data) {
    respond(to: url) { url in (data, URL.response(url)) }
  }

  func respond(to url: URL, error: any Error) {
    respond(to: url) { _ in throw error }
  }

  func waitRespond(to url: URL, data: Data? = nil) async -> AsyncSemaphore {
    let asyncSemaphore = AsyncSemaphore(value: 0)
    respond(to: url) { url in
      try await asyncSemaphore.waitUnlessCancelled()
      return (data ?? url.dataRepresentation, URL.response(url))
    }
    return asyncSemaphore
  }

  func waitRespond(to url: URL, error: any Error) async -> AsyncSemaphore {
    let asyncSemaphore = AsyncSemaphore(value: 0)
    respond(to: url) { url in
      try await asyncSemaphore.waitUnlessCancelled()
      throw error
    }
    return asyncSemaphore
  }

  func releaseWaitRespond(to url: URL, data: Data? = nil) async -> (
    started: AsyncSemaphore, finish: AsyncSemaphore
  ) {
    let startedSemaphore = AsyncSemaphore(value: 0)
    let finishSemaphore = AsyncSemaphore(value: 0)
    respond(to: url) { url in
      startedSemaphore.signal()
      try await finishSemaphore.waitUnlessCancelled()
      return (data ?? url.dataRepresentation, URL.response(url))
    }
    return (started: startedSemaphore, finish: finishSemaphore)
  }

  func releaseWaitRespond(to url: URL, error: any Error) async -> (
    started: AsyncSemaphore, finish: AsyncSemaphore
  ) {
    let startedSemaphore = AsyncSemaphore(value: 0)
    let finishSemaphore = AsyncSemaphore(value: 0)
    respond(to: url) { url in
      startedSemaphore.signal()
      try await finishSemaphore.waitUnlessCancelled()
      throw error
    }
    return (started: startedSemaphore, finish: finishSemaphore)
  }

  // Like a background URLSession, these list a terminal task until its delegate
  // callback has run, and not while the app's asynchronous finalization continues.
  func finishDownload(taskID: URLSessionDownloadTask.ID, didFinishDownloadingTo location: URL)
    async throws
  {
    let task = try #require(downloadTasks[id: taskID])
    await task.assertResumed()
    let finalization = cacheBackgroundDelegate.finishDownload(task, in: self, at: location)
    downloadTasks { $0.remove(id: taskID) }
    await finalization?.value
  }

  func failDownload(taskID: URLSessionDownloadTask.ID, error: any Error) async throws {
    let task = try #require(downloadTasks[id: taskID])
    await task.assertResumed()
    let finalization = cacheBackgroundDelegate.failDownload(task, in: self, with: error)
    downloadTasks { $0.remove(id: taskID) }
    await finalization.value
  }

  func progressDownload(
    taskID: URLSessionDownloadTask.ID,
    totalBytesWritten: Int64,
    totalBytesExpectedToWrite: Int64
  ) async throws {
    guard totalBytesExpectedToWrite > 0 else { return }
    let task = try #require(downloadTasks[id: taskID])
    await task.assertResumed()
    await cacheBackgroundDelegate.urlSession(
      self,
      downloadTask: task,
      didWriteData: totalBytesWritten,
      totalBytesWritten: totalBytesWritten,
      totalBytesExpectedToWrite: totalBytesExpectedToWrite
    )
  }
}
