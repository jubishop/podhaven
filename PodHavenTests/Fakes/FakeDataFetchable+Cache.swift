// Copyright Justin Bishop, 2025

import FactoryKit
import Foundation
import IdentifiedCollections
import PodHavenData
import PodHavenKit
import PodHavenKitTesting
import Testing

@testable import PodHaven

extension Container {
  var fakeCacheManagerSession: Factory<FakeDataFetchable> {
    Factory(self) { .failingUnconfiguredRequests() }.scope(.cached)
  }

  var fakePublisherTranscriptSession: Factory<FakeDataFetchable> {
    Factory(self) { .failingUnconfiguredRequests() }.scope(.cached)
  }
}

// Ends and advances downloads through the cache's delegate, as the system does.
extension FakeDataFetchable {
  // Like a background URLSession, these list a terminal task until its delegate
  // callback has run, and not while the app's asynchronous finalization continues.
  func finishDownload(taskID: URLSessionDownloadTask.ID, didFinishDownloadingTo location: URL)
    async throws
  {
    let task = try #require(downloadTasks[id: taskID])
    await task.assertResumed()
    let finalization = Container.shared.cacheBackgroundDelegate()
      .finishDownload(task, in: self, at: location)
    downloadTasks { $0.remove(id: taskID) }
    await finalization?.value
  }

  func failDownload(taskID: URLSessionDownloadTask.ID, error: any Error) async throws {
    let task = try #require(downloadTasks[id: taskID])
    await task.assertResumed()
    let finalization = Container.shared.cacheBackgroundDelegate()
      .failDownload(task, in: self, with: error)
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
    await Container.shared.cacheBackgroundDelegate()
      .urlSession(
        self,
        downloadTask: task,
        didWriteData: totalBytesWritten,
        totalBytesWritten: totalBytesWritten,
        totalBytesExpectedToWrite: totalBytesExpectedToWrite
      )
  }
}
