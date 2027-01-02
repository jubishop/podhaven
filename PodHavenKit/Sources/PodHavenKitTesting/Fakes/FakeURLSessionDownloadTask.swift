// Copyright Justin Bishop, 2025

public import Foundation
public import PodHavenData
public import PodHavenKit
public import Tagged

public actor FakeURLSessionDownloadTask: DownloadingTask {
  public nonisolated let taskID: URLSessionDownloadTask.ID
  public nonisolated let taskDescription: String?
  public nonisolated let originalRequest: URLRequest?

  public nonisolated let isResumed = ThreadSafe(false)
  public nonisolated let isCancelled = ThreadSafe(false)
  public nonisolated let cancelledLatch = AsyncLatch<Void>()

  public init(
    taskID: URLSessionDownloadTask.ID = URLSessionDownloadTask.ID(
      Int.random(in: 1_000_000...9_999_999)
    ),
    taskDescription: String? = nil,
    originalRequest: URLRequest? = nil
  ) {
    self.taskID = taskID
    self.taskDescription = taskDescription
    self.originalRequest = originalRequest
  }

  public nonisolated func resume() {
    isResumed(true)
  }

  public nonisolated func cancel() {
    isCancelled(true)
    cancelledLatch.open()
  }

  public func assertResumed(_ resumed: Bool = true) {
    Assert.precondition(
      isResumed() == resumed,
      "Expected resumed to be \(resumed) but was \(isResumed())"
    )
  }
}
