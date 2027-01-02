// Copyright Justin Bishop, 2026

import FactoryKit
import Foundation
import PodHavenData
import PodHavenKit
import PodHavenKitTesting
import Testing

@testable import PodHaven

@Suite("Worker task priorities", .container)
struct WorkerTaskPriorityTests {
  enum Process: String, CaseIterable, Sendable {
    case silenceAnalysis
    case transcription
    case embeddingComputation
    case publisherTranscripts
    case cachePurge
    case feedRefresh

    var priority: TaskPriority { self == .feedRefresh ? .utility : .background }

    func register() throws {
      switch self {
      case .silenceAnalysis: Container.shared.silenceProcessor().register()
      case .transcription: Container.shared.transcriptionProcessor().register()
      case .embeddingComputation: Container.shared.embeddingProcessor().register()
      case .publisherTranscripts: Container.shared.publisherTranscriptProcessor().register()
      case .cachePurge:
        // A launch's CacheManager creates the cache directory before any purge.
        try Container.shared.fileManager().createDirectory(at: CachedURL.directory)
        Container.shared.cachePurger().register()
      case .feedRefresh: Container.shared.refreshScheduler().register()
      }
    }
  }

  @Test("every background task the app may schedule is tested")
  func coversEveryBackgroundTask() throws {
    let permitted = try #require(
      Bundle.main.object(forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers") as? [String]
    )
    #expect(
      Set(permitted) == Set(Process.allCases.map { "\(AppInfo.bundleIdentifier).\($0.rawValue)" })
    )
  }

  @Test(
    "OS grants request each process priority and complete its work",
    .timeLimit(.minutes(5)),
    arguments: Process.allCases
  )
  func backgroundExecution(process: Process) async throws {
    _ = Container.shared.appDB()
    let fake = try #require(Container.shared.bgTaskScheduler() as? FakeBGTaskScheduler)
    try process.register()
    let requests = ThreadSafe<[TaskPriority?]>([])
    Container.shared.taskPriority
      .context(.test) {
        { requested in
          requests { $0.append(requested) }
          return nil
        }
      }
      .reset(.scope)
    let expectedPriority = Task.currentPriority
    let task = try #require(
      fake.launchTask(withIdentifier: "\(AppInfo.bundleIdentifier).\(process.rawValue)")
    )
    defer { task.expire() }
    #expect(requests().first == process.priority)
    try await task.completed.wait()
    #expect(task.completionResults == [true])
    #expect(task.completionBasePriorities == [expectedPriority])
  }
}
