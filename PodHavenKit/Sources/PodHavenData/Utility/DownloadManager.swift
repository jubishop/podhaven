// Copyright Justin Bishop, 2025

public import Foundation
import IdentifiedCollections
import Logging
import PodHavenKit

typealias DownloadResult = Result<DownloadData, any Error>

public struct DownloadData: Equatable, Hashable, Sendable {
  let url: URL
  public let data: Data
  public let validators: HTTPValidators?

  package init(url: URL, data: Data, validators: HTTPValidators?) {
    self.url = url
    self.data = data
    self.validators = validators
  }
}

public actor DownloadTask: Identifiable {
  typealias RawValue = URL

  public nonisolated var id: URL { url }

  let url: URL
  package var finished: Bool { finishedLatch.isOpen }

  private let request: URLRequest
  private let session: any DataFetchable
  private let byteLimit: Int
  private let beganLatch = AsyncLatch<Void>()
  private let finishedLatch = AsyncLatch<DownloadResult>()
  private var fetchTask: Task<DownloadData, any Error>?
  private weak var owner: DownloadManager?

  public func downloadBegan() async throws {
    try await beganLatch.wait()
  }

  public func downloadFinished() async throws -> DownloadData {
    let result = try await finishedLatch.wait()
    return try result.get()
  }

  public func cancel() async {
    guard !finishedLatch.isOpen else { return }
    // Capture-then-clear so concurrent cancel()s after this point are no-ops
    // and the owner is notified at most once per task.
    let owner = self.owner
    self.owner = nil
    finalizeCancelled()
    await owner?.handleDirectCancel(self)
  }

  // MARK: - Fileprivate Methods

  fileprivate nonisolated var cancelled: Bool {
    guard case .failure(let error)? = finishedLatch.openValue else { return false }
    return error is CancellationError
  }

  fileprivate init(
    url: URL,
    validators: HTTPValidators?,
    session: any DataFetchable,
    byteLimit: Int,
    owner: DownloadManager
  ) {
    self.url = url
    if let validators {
      request = validators.conditionalRequest(for: url)
    } else {
      request = URLRequest(url: url)
    }
    self.session = session
    self.byteLimit = byteLimit
    self.owner = owner
  }

  // Cancellation initiated by the owning manager. The manager has already
  // removed the task from its state, so we skip the owner callback.
  fileprivate func cancelFromOwner() {
    guard !finishedLatch.isOpen else { return }
    owner = nil
    finalizeCancelled()
  }

  fileprivate func download() async {
    guard !finishedLatch.isOpen else { return }

    beganLatch.open()

    let fetchTask = Task { [session, request, byteLimit, url] () async throws -> DownloadData in
      let (data, response) = try await session.validatedResponse(
        for: request,
        byteLimit: byteLimit
      )
      return DownloadData(url: url, data: data, validators: HTTPValidators(response))
    }
    self.fetchTask = fetchTask
    defer { self.fetchTask = nil }

    do {
      finishedLatch.open(.success(try await fetchTask.value))
    } catch {
      finishedLatch.open(.failure(error))
    }
  }

  // MARK: - Private Helpers

  private func finalizeCancelled() {
    fetchTask?.cancel()
    beganLatch.open()
    finishedLatch.open(.failure(CancellationError()))
  }
}

public actor DownloadManager {
  private static let log = Log.as(LogSubsystem.App.downloadManager)

  private var activeDownloads: [URL: DownloadTask] = [:]
  private var pendingDownloads: IdentifiedArray<URL, DownloadTask> = []
  private let session: any DataFetchable
  private let byteLimit: Int
  private let maxConcurrentDownloads: Int

  public init(session: any DataFetchable, byteLimit: Int, maxConcurrentDownloads: Int = 32) {
    self.session = session
    self.byteLimit = byteLimit
    self.maxConcurrentDownloads = maxConcurrentDownloads
  }

  public func addURL(_ url: URL, validators: HTTPValidators? = nil) -> DownloadTask {
    defer {
      Self.log.trace(
        """
        addURL: \(url.hash())
          activeDownloads: \(activeDownloads.keys.map { $0.hash() })
          pendingDownloads: \(pendingDownloads.map { $0.url.hash() })
        """
      )
    }

    if let activeDownload = activeDownloads[url] {
      guard activeDownload.cancelled else { return activeDownload }
      activeDownloads.removeValue(forKey: url)
    }

    if let pendingDownload = pendingDownloads[id: url] {
      guard pendingDownload.cancelled else { return pendingDownload }
      pendingDownloads.remove(id: url)
    }

    let download = DownloadTask(
      url: url,
      validators: validators,
      session: session,
      byteLimit: byteLimit,
      owner: self
    )
    pendingDownloads.append(download)

    startNextDownload()
    return download
  }

  public func cancelAllDownloads() async {
    let activeDownloadTasks = Array(activeDownloads.values)
    let pendingDownloadTasks = Array(pendingDownloads)
    activeDownloads.removeAll()
    pendingDownloads.removeAll()

    for downloadTask in activeDownloadTasks {
      await downloadTask.cancelFromOwner()
    }
    for downloadTask in pendingDownloadTasks {
      await downloadTask.cancelFromOwner()
    }
  }

  // MARK: - Fileprivate Helpers

  // Called by DownloadTask when the task was cancelled directly (not via
  // cancelAllDownloads). Keep manager state in sync and free the concurrency
  // slot the cancelled task was holding.
  fileprivate func handleDirectCancel(_ downloadTask: DownloadTask) {
    let url = downloadTask.url
    if activeDownloads[url] === downloadTask {
      activeDownloads.removeValue(forKey: url)
      startNextDownload()
    } else if pendingDownloads[id: url] === downloadTask {
      pendingDownloads.remove(id: url)
    }
  }

  // MARK: - Private Helpers

  private func startNextDownload() {
    guard
      activeDownloads.count < maxConcurrentDownloads,
      !pendingDownloads.isEmpty
    else { return }
    let nextDownloadTask = pendingDownloads.removeFirst()
    activeDownloads[nextDownloadTask.id] = nextDownloadTask
    executeDownload(nextDownloadTask)
  }

  private func executeDownload(_ downloadTask: DownloadTask) {
    Task {  // Intentionally not weak so the Manager isn't deallocated before tasks complete
      await downloadTask.download()
      if activeDownloads[downloadTask.url] === downloadTask {
        activeDownloads.removeValue(forKey: downloadTask.url)
      }
      Task { startNextDownload() }
    }
  }
}
