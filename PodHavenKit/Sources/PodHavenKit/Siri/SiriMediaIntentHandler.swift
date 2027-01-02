// Copyright Justin Bishop, 2026

#if os(iOS)
public import Foundation
public import Intents
import Logging
import Synchronization

public final class SiriMediaIntentHandler: NSObject, INPlayMediaIntentHandling, Sendable {
  public typealias Completion = @Sendable (INPlayMediaIntentResponse) -> Void
  public typealias PlaybackSelection = @MainActor @Sendable (SiriMediaSelection?) -> Void
  public typealias Playback = @MainActor @Sendable (UUID, @escaping Completion) -> PlaybackSelection
  private let catalog: @Sendable () async throws -> SiriCatalog
  private let authorized: @Sendable () -> Bool
  private let playback: Playback?
  private let diagnostic: @Sendable (SiriResolutionOperation.Summary) -> Void
  private let latestHandle = Mutex<UUID?>(nil)
  private static let log = Log.as(LogSubsystem.Siri.mediaIntentHandler)

  public init(
    catalog: @escaping @Sendable () async throws -> SiriCatalog,
    authorized: @escaping @Sendable () -> Bool,
    diagnostic: @escaping @Sendable (SiriResolutionOperation.Summary) -> Void = { _ in },
    playback: Playback? = nil
  ) {
    self.catalog = catalog
    self.authorized = authorized
    self.diagnostic = diagnostic
    self.playback = playback
  }

  public func resolveMediaItems(
    for intent: INPlayMediaIntent,
    with completion: @escaping @Sendable ([INPlayMediaMediaItemResolutionResult]) -> Void
  ) {
    let request = Result { try SiriMediaRequest(intent) }
    let operation = SiriResolutionOperation(mode: "resolve", intent: intent, report: diagnostic)
    Task {
      do {
        let (_, entries) = try await Self.lookup(
          request,
          catalog: catalog,
          authorized: authorized,
          operation: operation
        )
        guard authorized() else { throw SiriMediaFailure.unauthorized }
        let results = try await Self.resolutionResults(entries)
        guard authorized() else { throw SiriMediaFailure.unauthorized }
        completion(results)
      } catch SiriMediaFailure.needsName {
        completion([.needsValue()])
      } catch SiriMediaFailure.unauthorized {
        completion([.unsupported(forReason: .restrictedContent)])
      } catch {
        Self.log.caughtError("Siri media resolution failed", error)
        completion([.unsupported()])
      }
    }
  }

  @concurrent private static func resolutionResults(_ entries: [SiriCatalog.Entry]) async throws
    -> sending [INPlayMediaMediaItemResolutionResult]
  {
    let items = try entries.map { try $0.mediaItem() }
    if items.count == 1 { return INPlayMediaMediaItemResolutionResult.successes(with: items) }
    return [.disambiguation(with: items)]
  }

  public func confirm(intent: INPlayMediaIntent, completion: @escaping Completion) {
    select(intent, mode: "confirm", completion: completion)
  }

  public func handle(intent: INPlayMediaIntent, completion: @escaping Completion) {
    select(intent, mode: "handle", completion: completion)
  }

  private func select(_ intent: INPlayMediaIntent, mode: String, completion: @escaping Completion) {
    let request = Result { try SiriMediaRequest(intent) }
    let operation = SiriResolutionOperation(mode: mode, intent: intent, report: diagnostic)
    let id = UUID()
    if mode == "handle" { latestHandle.withLock { $0 = id } }
    Task {
      guard mode != "handle" || latestHandle.withLock({ $0 == id }) else {
        completion(INPlayMediaIntentResponse(code: .failure, userActivity: nil))
        return
      }
      let acceptSelection: PlaybackSelection?
      if mode == "handle", let playback {
        do {
          acceptSelection = try await preparePlayback(
            playback,
            id: id,
            operationID: operation.id,
            completion: completion
          )
        } catch {
          Self.log.caughtError("Siri playback request superseded before catalog work", error)
          completion(INPlayMediaIntentResponse(code: .failure, userActivity: nil))
          return
        }
      } else {
        acceptSelection = nil
      }
      do {
        let (generation, matches) = try await Self.lookup(
          request,
          catalog: catalog,
          authorized: authorized,
          operation: operation
        )
        guard authorized() else { throw SiriMediaFailure.unauthorized }
        guard matches.count == 1, let entry = matches.first else {
          throw SiriMediaFailure.ambiguous
        }
        if mode == "confirm" {
          completion(INPlayMediaIntentResponse(code: .ready, userActivity: nil))
          return
        }
        guard latestHandle.withLock({ $0 == id }) else { throw CancellationError() }
        let selected = SiriMediaSelection(
          identity: entry.identity,
          title: entry.displayTitle,
          catalogGeneration: generation
        )
        if let acceptSelection {
          await acceptSelection(selected)
        } else {
          completion(INPlayMediaIntentResponse(code: .handleInApp, userActivity: nil))
        }
      } catch {
        Self.log.caughtError("Siri media selection failed", error)
        if let acceptSelection {
          await acceptSelection(nil)
        } else {
          completion(INPlayMediaIntentResponse(code: .failure, userActivity: nil))
        }
      }
    }
  }

  @MainActor private func preparePlayback(
    _ playback: Playback,
    id: UUID,
    operationID: UUID,
    completion: @escaping Completion
  ) throws -> PlaybackSelection {
    guard latestHandle.withLock({ $0 == id }) else { throw CancellationError() }
    return playback(operationID, completion)
  }

  @concurrent private static func lookup(
    _ request: Result<SiriMediaRequest, any Error>,
    catalog: @Sendable () async throws -> SiriCatalog,
    authorized: @Sendable () -> Bool,
    operation: SiriResolutionOperation
  ) async throws -> (UUID, [SiriCatalog.Entry]) {
    try await SiriResolutionOperation.$current.withValue(operation) {
      do {
        guard authorized() else { throw SiriMediaFailure.unauthorized }
        let request = try request.get()
        let snapshot = try await catalog()
        operation.begin(.match)
        let entries = try snapshot.matches(request)
        operation.finish(
          outcome: entries.count == 1 ? "unique" : "ambiguous",
          matches: entries.count
        )
        return (snapshot.generation, entries)
      } catch {
        let outcome: String
        switch error {
        case SiriMediaFailure.noMatch: outcome = "noMatch"
        case SiriMediaFailure.needsName: outcome = "needsName"
        case SiriMediaFailure.unsupported: outcome = "unsupported"
        case SiriMediaFailure.unauthorized: outcome = "unauthorized"
        default: outcome = "failed"
        }
        operation.finish(outcome: outcome, matches: outcome == "noMatch" ? 0 : nil)
        throw error
      }
    }
  }
}

public final class SiriResolutionJournal: Sendable {
  public struct Record: Codable, Sendable {
    public let summary: SiriResolutionOperation.Summary
    public let sessionID: String
    public let version: String
    public let build: String
    public let commit: String
    public let process: String
  }

  public static let maximumBytes = 16 * 1024
  private let url: URL
  private let sessionID: String
  private let version: String
  private let build: String
  private let commit: String
  private let process: String
  private let lock = Mutex(())
  private static let log = Log.as(LogSubsystem.Siri.resolutionJournal)

  public init(
    url: URL,
    sessionID: String,
    version: String,
    build: String,
    commit: String,
    process: String
  ) {
    self.url = url
    self.sessionID = sessionID
    self.version = version
    self.build = build
    self.commit = commit
    self.process = process
  }

  public func record(_ summary: SiriResolutionOperation.Summary) {
    lock.withLock { _ in
      var records = read()
      records.removeAll { $0.summary.operationID == summary.operationID }
      records.append(
        Record(
          summary: summary,
          sessionID: sessionID,
          version: version,
          build: build,
          commit: commit,
          process: process
        )
      )
      records = Array(records.suffix(16))
      do {
        var data = try JSONEncoder().encode(records)
        while data.count > Self.maximumBytes && !records.isEmpty {
          records.removeFirst()
          data = try JSONEncoder().encode(records)
        }
        try FileManager.default.createDirectory(
          at: url.deletingLastPathComponent(),
          withIntermediateDirectories: true
        )
        try data.write(
          to: url,
          options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        )
      } catch {
        Self.log.caughtError("Could not retain Siri resolution summary", error)
      }
    }
  }

  public func read() -> [Record] {
    guard FileManager.default.fileExists(atPath: url.path) else { return [] }
    do {
      let handle = try FileHandle(forReadingFrom: url)
      let data: Data?
      do { data = try handle.read(upToCount: Self.maximumBytes + 1) } catch {
        do { try handle.close() } catch {
          Self.log.caughtError("Could not close Siri summary", error)
        }
        throw error
      }
      try handle.close()
      guard let data, data.count <= Self.maximumBytes else { throw SiriMediaFailure.unavailable }
      return Array(try JSONDecoder().decode([Record].self, from: data).suffix(16))
    } catch {
      Self.log.caughtError("Could not read retained Siri resolution summary", error)
      return []
    }
  }
}
#endif
