// Copyright Justin Bishop, 2025

public import FactoryKit
public import Foundation
public import IdentifiedCollections
public import PodHavenData
public import PodHavenKit
public import Semaphore
public import Tagged
import Testing

extension Container {
  public var fakeITunesServiceSession: Factory<FakeDataFetchable> {
    Factory(self) { .failingUnconfiguredRequests() }.scope(.cached)
  }

  public var fakePodcastFeedSession: Factory<FakeDataFetchable> {
    Factory(self) { .failingUnconfiguredRequests() }.scope(.cached)
  }

  public var fakePublisherTranscriptSession: Factory<FakeDataFetchable> {
    Factory(self) { .failingUnconfiguredRequests() }.scope(.cached)
  }
}

public actor FakeDataFetchable: DataFetchable {
  public typealias DataHandler = @Sendable (URL) async throws -> (Data, URLResponse)
  public typealias RequestHandler = @Sendable (URLRequest) async throws -> (Data, URLResponse)

  private static let chunkSize = 64 * 1024

  private var defaultHandler: DataHandler
  private var fakeHandlers: [URL: RequestHandler] = [:]
  public private(set) var requests: [URL] = []
  public private(set) var sentRequests: [URLRequest] = []
  public private(set) var cancelledRequests: [URL] = []
  public private(set) var activeRequests = 0
  public private(set) var maxActiveRequests = 0

  public nonisolated let downloadTasks = ThreadSafe<
    IdentifiedArray<URLSessionDownloadTask.ID, FakeURLSessionDownloadTask>
  >(IdentifiedArray(id: \.taskID))

  // Parks `allCreatedTasks` calls before they list the tasks.
  public nonisolated let allCreatedTasksHold = CallHold()

  public init(
    defaultHandler: @escaping DataHandler = { url in
      (url.dataRepresentation, URL.response(url))
    }
  ) {
    self.defaultHandler = defaultHandler
  }

  // A request that no test configured fails the test instead of quietly succeeding.
  public static func failingUnconfiguredRequests() -> FakeDataFetchable {
    FakeDataFetchable { url in
      Issue.record("Request to unconfigured URL \(url)")
      throw TestError.unconfiguredRequest(url)
    }
  }

  // MARK: - DataFetchable

  public func data(for urlRequest: URLRequest) async throws -> (Data, URLResponse) {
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

  public func data(from url: URL) async throws -> (Data, URLResponse) {
    try await data(for: URLRequest(url: url))
  }

  public nonisolated func dataTaskEvents(for request: URLRequest)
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

  public var allCreatedTasks: IdentifiedArray<URLSessionDownloadTask.ID, any DownloadingTask> {
    get async {
      await allCreatedTasksHold.park()
      return IdentifiedArray(
        uniqueElements: downloadTasks().map { $0 as any DownloadingTask },
        id: \.taskID
      )
    }
  }

  public nonisolated func createDownloadTask(with request: URLRequest, taskDescription: String)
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

  public func setDefaultHandler(_ handler: @escaping DataHandler) {
    defaultHandler = handler
  }

  public func clearCustomHandler(for url: URL) {
    fakeHandlers.removeValue(forKey: url)
  }

  public func respond(to url: URL, with handler: @escaping DataHandler) {
    fakeHandlers[url] = { _ in try await handler(url) }
  }

  public func respond(toRequestsFor url: URL, with handler: @escaping RequestHandler) {
    fakeHandlers[url] = handler
  }

  public func respond(to url: URL, data: Data) {
    respond(to: url) { url in (data, URL.response(url)) }
  }

  public func respond(to url: URL, error: any Error) {
    respond(to: url) { _ in throw error }
  }

  public func waitRespond(to url: URL, data: Data? = nil) async -> AsyncSemaphore {
    let asyncSemaphore = AsyncSemaphore(value: 0)
    respond(to: url) { url in
      try await asyncSemaphore.waitUnlessCancelled()
      return (data ?? url.dataRepresentation, URL.response(url))
    }
    return asyncSemaphore
  }

  public func waitRespond(to url: URL, error: any Error) async -> AsyncSemaphore {
    let asyncSemaphore = AsyncSemaphore(value: 0)
    respond(to: url) { url in
      try await asyncSemaphore.waitUnlessCancelled()
      throw error
    }
    return asyncSemaphore
  }

  public func releaseWaitRespond(to url: URL, data: Data? = nil) async -> (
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

  public func releaseWaitRespond(to url: URL, error: any Error) async -> (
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
}
