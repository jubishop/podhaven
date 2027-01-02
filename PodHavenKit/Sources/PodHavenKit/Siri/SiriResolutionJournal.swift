// Copyright Justin Bishop, 2026

public import Foundation
import Logging
import Synchronization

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
