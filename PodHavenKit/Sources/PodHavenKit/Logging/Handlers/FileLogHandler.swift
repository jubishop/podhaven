// Copyright Justin Bishop, 2026

import FactoryKit
public import Foundation
public import Logging
import os

// Rolling NDJSON file sink with per-call-site rate limiting. Throttling applies
// only to this handler; MultiplexLogHandler siblings (OSLog, Sentry, etc.) are
// unchanged.
public struct FileLogHandler: LogHandler {
  public static let sessionID = UUID().uuidString

  public enum HistoryPolicy {
    case rolling
    case preservePreviousSession
  }

  // MARK: - Writer

  // File state is confined to `queue`; admission state uses its own lock.
  fileprivate final class Writer: @unchecked Sendable {
    // Writer I/O failures and housekeeping (truncation notice, close errors).
    // OSLog only — never NDJSON; swift-log would re-enter this handler's queue.
    private static let writerOSLog = os.Logger(subsystem: "PodHaven", category: "FileLogWriter")

    private static let truncationWindowBytes = 64 * 1024

    private static let standInMessagePrefixLength = 256

    // Per-call-site rate limit. A runaway log site (e.g. a tight observation
    // loop) can otherwise fill the whole rolling buffer in seconds, evicting
    // the history that explains how the runaway began. Each call site gets a
    // token bucket; once it is spent, further entries are dropped and counted,
    // and the next entry that gets through is preceded by a one-line summary.
    private static let rateLimitBurst = 50.0
    private static let rateLimitTokensPerSecond = 1.0
    private static let maximumPendingRecords = 256

    // Buckets are never evicted: one entry per distinct (file, line) for the
    // Writer lifetime. That is acceptable — typical site count stays modest
    // relative to log volume, and flush only iterates sites with pending drops.

    let fileURL: URL
    let maxFileSizeBytes: Int
    let targetFileSizeBytes: Int
    private let historyPolicy: HistoryPolicy
    private let previousHistory: Data
    // Recent tails write a larger record as a bounded stand-in, so one record
    // cannot evict the current process's earlier records.
    private let recordLimitBytes: Int?
    private let queue: DispatchQueue
    private let clockNow: @Sendable () -> ContinuousClock.Instant

    private struct AdmissionState {
      var buckets: [RateKey: RateBucket] = [:]
      var pendingRecords = 0
    }

    private let admission = ThreadSafe(AdmissionState())
    private let encoder = JSONEncoder()

    // Reused across writes; closed and reopened around truncation's inode swap.
    private var appendHandle: FileHandle?

    init(
      fileURL: URL,
      maxFileSizeBytes: Int,
      targetFileSizeBytes: Int,
      historyPolicy: HistoryPolicy
    ) {
      self.fileURL = fileURL
      self.maxFileSizeBytes = maxFileSizeBytes
      self.targetFileSizeBytes = targetFileSizeBytes
      self.historyPolicy = historyPolicy
      var previousHistory = Data()
      var recordLimitBytes: Int?
      if case .preservePreviousSession = historyPolicy {
        let previousHistoryLimitBytes = min(maxFileSizeBytes / 2, targetFileSizeBytes / 2)
        recordLimitBytes = (targetFileSizeBytes - previousHistoryLimitBytes) / 4
        do {
          previousHistory = try Self.completeTail(at: fileURL, maxBytes: previousHistoryLimitBytes)
          try previousHistory.write(to: fileURL, options: .atomic)
        } catch {
          Self.writerOSLog.error(
            "Failed to prepare previous-session log history: \(error.localizedDescription, privacy: .public)"
          )
        }
      }
      self.previousHistory = previousHistory
      self.recordLimitBytes = recordLimitBytes
      self.clockNow = Container.shared.continuousClockNow()
      let fileName = fileURL.deletingPathExtension().lastPathComponent
      self.queue = DispatchQueue(
        label: "\(AppInfo.bundleIdentifier).FileLogHandler.Writer.\(fileName)",
        qos: .background
      )
      queue.async { Self.removeLeftoverTruncationFiles(of: fileURL) }
    }

    deinit {
      queue.sync(execute: finishPendingWork)
    }

    // Do not call swift-log or sync-log through FileLogHandler from `queue`;
    // nested queue.sync deadlocks.
    func log(
      level: Logging.Logger.Level,
      context: SuppressionContext,
      synchronously: Bool,
      makeEntry: @escaping @Sendable () -> Entry
    ) {
      let critical = level == .critical
      let key = RateKey(file: context.file, line: context.line)
      let suppressed: Int
      if critical {
        suppressed = takeSuppressedCount(for: key)
      } else {
        guard let admitted = admit(context) else { return }
        suppressed = admitted
      }
      let work: @Sendable () -> Void = { [weak self] in
        guard let self else { return }
        defer {
          if !critical { self.admission { $0.pendingRecords -= 1 } }
        }
        let result = self.writeEntry(
          makeEntry(),
          suppressed: suppressed,
          chargedRateLimitToken: !critical
        )
        Self.emitOSLogOnly(result)
      }
      if critical || synchronously {
        queue.sync(execute: work)
      } else {
        queue.async(execute: work)
      }
    }

    private func admit(_ context: SuppressionContext) -> Int? {
      let now = clockNow()
      let key = RateKey(file: context.file, line: context.line)
      return admission { state in
        var bucket =
          state.buckets[key]
          ?? RateBucket(
            tokens: Self.rateLimitBurst,
            lastRefill: now,
            suppressedCount: 0,
            lastContext: context
          )
        let elapsedSeconds = max(0, Self.secondsBetween(bucket.lastRefill, now))
        bucket.tokens = min(
          Self.rateLimitBurst,
          bucket.tokens + elapsedSeconds * Self.rateLimitTokensPerSecond
        )
        bucket.lastRefill = max(bucket.lastRefill, now)
        bucket.lastContext = context
        let accepted = bucket.tokens >= 1 && state.pendingRecords < Self.maximumPendingRecords
        let suppressed: Int?
        if accepted {
          bucket.tokens -= 1
          state.pendingRecords += 1
          suppressed = bucket.suppressedCount
          bucket.suppressedCount = 0
        } else {
          bucket.suppressedCount += 1
          suppressed = nil
        }
        state.buckets[key] = bucket
        return suppressed
      }
    }

    private func refundToken(for key: RateKey) {
      admission { state in
        guard var bucket = state.buckets[key] else { return }
        bucket.tokens = min(Self.rateLimitBurst, bucket.tokens + 1)
        state.buckets[key] = bucket
      }
    }

    func flush() {
      queue.sync(execute: finishPendingWork)
    }

    // Waiting raises the queued work to the caller's priority, so it runs even while the
    // system gives background work no CPU time.
    func flush(timeout: DispatchTimeInterval) -> Bool {
      let work = DispatchWorkItem { self.finishPendingWork() }
      queue.async(execute: work)
      return work.wait(timeout: .now() + timeout) == .success
    }

    private func finishPendingWork() {
      let result = flushPendingSuppressions()
      closeAppendHandle()
      Self.emitOSLogOnly(result)
    }

    private enum WriteResult {
      case ok
      case message(String)
      case failed(any Error)
    }

    private func writeEntry(
      _ entry: Entry,
      suppressed: Int,
      chargedRateLimitToken: Bool
    ) -> WriteResult {
      dispatchPrecondition(condition: .onQueue(queue))
      let key = RateKey(file: entry.file, line: entry.line)
      var suppressed = suppressed
      var appended = false
      // Same (file, line) as the suppressed entries, so this entry's own context
      // attributes the summary correctly.
      let summaryContext = SuppressionContext.from(entry: entry)
      do {
        // The real entry is always appended right after, and appendEntry
        // returns the post-write file size — so the single truncation check
        // below already accounts for this summary line's bytes too.
        if suppressed > 0 {
          try appendEntry(
            suppressionSummary(context: summaryContext, suppressed: suppressed)
          )
          suppressed = 0
        }
        let currentSize = try appendEntry(entry)
        appended = true
        guard currentSize > UInt64(maxFileSizeBytes) else { return .ok }
        guard let truncation = try truncateIfNeeded() else { return .ok }
        return .message(
          "Log truncated from \(truncation.originalSize) to \(truncation.newSize) bytes"
        )
      } catch {
        restoreSuppressedCount(suppressed, for: key)
        if !appended, chargedRateLimitToken { refundToken(for: key) }
        return .failed(error)
      }
    }

    private static func emitOSLogOnly(_ result: WriteResult) {
      switch result {
      case .ok:
        break
      case .message(let message):
        Self.writerOSLog.info("\(message, privacy: .public)")
      case .failed(let error):
        Self.writerOSLog.error(
          "Failed to write log entry: \(error.localizedDescription, privacy: .public)"
        )
      }
    }

    @discardableResult
    private func appendEntry(_ entry: Entry) throws -> UInt64 {
      dispatchPrecondition(condition: .onQueue(queue))
      var data = try encodedLine(entry)
      if let recordLimitBytes, data.count > recordLimitBytes {
        data = try standInLine(for: entry, originalBytes: data.count, limitBytes: recordLimitBytes)
      }

      let writeHandle = try appendHandle ?? Self.openForAppending(at: fileURL)
      appendHandle = writeHandle
      try writeHandle.write(contentsOf: data)
      return try writeHandle.offset()
    }

    private func encodedLine(_ entry: Entry) throws -> Data {
      var data = try encoder.encode(entry)
      data.append(0x0A)
      return data
    }

    private func standInLine(for entry: Entry, originalBytes: Int, limitBytes: Int) throws -> Data {
      var standIn = entry
      standIn.metadata = [
        "fileLog.originalRecordBytes": "\(originalBytes)",
        "fileLog.recordLimitBytes": "\(limitBytes)",
      ]
      let prefix = entry.message.prefix(Self.standInMessagePrefixLength)
      standIn.message = prefix.endIndex < entry.message.endIndex ? "\(prefix)…" : entry.message
      let line = try encodedLine(standIn)
      guard line.count > limitBytes else { return line }
      standIn.message = ""
      return try encodedLine(standIn)
    }

    private static func openForAppending(at fileURL: URL) throws -> FileHandle {
      if !FileManager.default.fileExists(atPath: fileURL.path) {
        FileManager.default.createFile(atPath: fileURL.path, contents: nil)
      }
      let handle = try FileHandle(forWritingTo: fileURL)
      _ = try handle.seekToEnd()
      return handle
    }

    private func closeAppendHandle() {
      dispatchPrecondition(condition: .onQueue(queue))
      if let openHandle = appendHandle {
        Self.close(openHandle)
      }
      appendHandle = nil
    }

    private static func close(_ handle: FileHandle) {
      do {
        try handle.close()
      } catch {
        writerOSLog.error(
          "Failed to close log file handle: \(error.localizedDescription, privacy: .public)"
        )
      }
    }

    // Windowed scan so the whole file is never read into memory at once.
    private static func firstNewlineOffset(
      in reader: FileHandle,
      atOrAfter start: Int
    ) throws -> UInt64? {
      try reader.seek(toOffset: UInt64(start))
      var offset = UInt64(start)
      while let window = try reader.read(upToCount: truncationWindowBytes), !window.isEmpty {
        if let newlineIndex = window.firstIndex(of: 0x0A) {
          return offset + UInt64(window.distance(from: window.startIndex, to: newlineIndex)) + 1
        }
        offset += UInt64(window.count)
      }
      return nil
    }

    private func truncateIfNeeded() throws -> (originalSize: Int, newSize: Int)? {
      let reader = try FileHandle(forReadingFrom: fileURL)
      defer { Self.close(reader) }

      let fileSize = try reader.seekToEnd()
      guard fileSize > UInt64(maxFileSizeBytes) else { return nil }

      if case .preservePreviousSession = historyPolicy {
        var retained = previousHistory
        retained.append(
          try Self.completeTail(
            at: fileURL,
            maxBytes: targetFileSizeBytes - previousHistory.count,
            sessionID: FileLogHandler.sessionID
          )
        )
        try retained.write(to: fileURL, options: .atomic)
        closeAppendHandle()
        return (originalSize: Int(fileSize), newSize: retained.count)
      }

      let bytesToRemove = Int(fileSize) - targetFileSizeBytes
      guard bytesToRemove > 0 else { return nil }

      let cutOffset: UInt64
      if let newlineOffset = try Self.firstNewlineOffset(in: reader, atOrAfter: bytesToRemove) {
        cutOffset = newlineOffset
      } else {
        Self.writerOSLog.warning(
          """
          Log truncation: no newline boundary; forcing cut at byte \
          offset \(bytesToRemove, privacy: .public)
          """
        )
        cutOffset = UInt64(bytesToRemove)
      }

      // Atomic swap so a crash mid-rewrite can't leave a corrupt log.
      let tempURL = fileURL.deletingLastPathComponent()
        .appendingPathComponent(Self.truncationFilePrefix(for: fileURL) + UUID().uuidString)
      do {
        FileManager.default.createFile(atPath: tempURL.path, contents: nil)
        let writer = try FileHandle(forWritingTo: tempURL)
        defer { Self.close(writer) }
        try reader.seek(toOffset: cutOffset)
        while let chunk = try reader.read(upToCount: Self.truncationWindowBytes), !chunk.isEmpty {
          try writer.write(contentsOf: chunk)
        }
        _ = try FileManager.default.replaceItemAt(fileURL, withItemAt: tempURL)
      } catch {
        do {
          try FileManager.default.removeItem(at: tempURL)
        } catch CocoaError.fileNoSuchFile {
          // Temp file was never created.
        } catch {
          Self.writerOSLog.error(
            "Failed to remove truncation temp file: \(error.localizedDescription, privacy: .public)"
          )
        }
        throw error
      }

      // The swap gave the file a new inode; drop the now-stale append handle.
      closeAppendHandle()

      return (originalSize: Int(fileSize), newSize: Int(fileSize - cutOffset))
    }

    private static func truncationFilePrefix(for fileURL: URL) -> String {
      "\(fileURL.lastPathComponent).truncate-"
    }

    // A process that exits mid-truncation leaves its temp file behind. Writers share a
    // directory, so each removes only its own and the legacy-named ones that earlier versions
    // wrote, never another writer's in-flight file.
    private static func removeLeftoverTruncationFiles(of fileURL: URL) {
      let directory = fileURL.deletingLastPathComponent()
      let ownPrefix = truncationFilePrefix(for: fileURL)
      let legacyPrefix = "truncate-"
      let names: [String]
      do {
        names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
      } catch {
        writerOSLog.error(
          "Failed to list leftover truncation files: \(error.localizedDescription, privacy: .public)"
        )
        return
      }
      for name in names {
        let legacy =
          name.hasPrefix(legacyPrefix)
          && UUID(uuidString: String(name.dropFirst(legacyPrefix.count))) != nil
        guard name.hasPrefix(ownPrefix) || legacy else { continue }
        do {
          try FileManager.default.removeItem(at: directory.appendingPathComponent(name))
        } catch CocoaError.fileNoSuchFile {
          // Already removed.
        } catch {
          writerOSLog.error(
            "Failed to remove leftover truncation file: \(error.localizedDescription, privacy: .public)"
          )
        }
      }
    }

    private static func completeTail(
      at fileURL: URL,
      maxBytes: Int,
      sessionID: String? = nil
    ) throws -> Data {
      guard maxBytes > 0, FileManager.default.fileExists(atPath: fileURL.path) else {
        return Data()
      }
      let reader = try FileHandle(forReadingFrom: fileURL)
      defer { Self.close(reader) }
      let size = try reader.seekToEnd()
      let start = size > UInt64(maxBytes) ? size - UInt64(maxBytes) - 1 : 0
      try reader.seek(toOffset: start)
      guard var data = try reader.read(upToCount: maxBytes + 1) else { return Data() }
      if start > 0 || data.count > maxBytes {
        guard let boundary = data.firstIndex(of: 0x0A) else { return Data() }
        data.removeSubrange(...boundary)
      }
      guard let end = data.lastIndex(of: 0x0A) else { return Data() }
      return completeRecords(in: Data(data[...end])) { record in
        sessionID == nil || record["sessionID"] as? String == sessionID
      }
    }

    static func completeRecords(in data: Data, where isIncluded: ([String: Any]) -> Bool) -> Data {
      var complete = Data()
      for line in data.split(separator: 0x0A) {
        let record: [String: Any]
        do {
          guard let object = try JSONSerialization.jsonObject(with: Data(line)) as? [String: Any]
          else { continue }
          record = object
        } catch {
          Self.writerOSLog.error(
            "Dropped an invalid prior log record: \(error.localizedDescription, privacy: .public)"
          )
          continue
        }
        guard isIncluded(record) else { continue }
        complete.append(contentsOf: line)
        complete.append(0x0A)
      }
      return complete
    }

    // MARK: - Rate Limiting

    private struct RateKey: Hashable {
      let file: String
      let line: UInt
    }

    fileprivate struct SuppressionContext: Sendable {
      let timestamp: Int64
      let subsystem: String
      let category: String
      let source: String
      let file: String
      let function: String
      let line: UInt

      static func from(entry: Entry) -> SuppressionContext {
        SuppressionContext(
          timestamp: entry.timestamp,
          subsystem: entry.subsystem,
          category: entry.category,
          source: entry.source,
          file: entry.file,
          function: entry.function,
          line: entry.line
        )
      }
    }

    private struct RateBucket {
      var tokens: Double
      var lastRefill: ContinuousClock.Instant
      var suppressedCount: Int
      var lastContext: SuppressionContext?
    }

    private func takeSuppressedCount(for key: RateKey) -> Int {
      admission { state in
        guard var bucket = state.buckets[key] else { return 0 }
        let count = bucket.suppressedCount
        bucket.suppressedCount = 0
        state.buckets[key] = bucket
        return count
      }
    }

    private func restoreSuppressedCount(_ count: Int, for key: RateKey) {
      guard count > 0 else { return }
      admission { state in
        guard var bucket = state.buckets[key] else { return }
        bucket.suppressedCount += count
        state.buckets[key] = bucket
      }
    }

    private func flushPendingSuppressions() -> WriteResult {
      dispatchPrecondition(condition: .onQueue(queue))
      let pending: [(RateKey, SuppressionContext, Int)] = admission { state in
        let pending = state.buckets.compactMap {
          key,
          bucket -> (RateKey, SuppressionContext, Int)? in
          guard bucket.suppressedCount > 0, let context = bucket.lastContext else { return nil }
          return (key, context, bucket.suppressedCount)
        }
        for (key, _, _) in pending {
          state.buckets[key]?.suppressedCount = 0
        }
        return pending
      }

      var failure: WriteResult = .ok
      for (key, context, suppressed) in pending {
        let summary = suppressionSummary(context: context, suppressed: suppressed)
        do {
          try appendEntry(summary)
        } catch {
          restoreSuppressedCount(suppressed, for: key)
          failure = .failed(error)
        }
      }
      do {
        if let truncation = try truncateIfNeeded() {
          if case .ok = failure {
            failure = .message(
              "Log truncated from \(truncation.originalSize) to \(truncation.newSize) bytes"
            )
          }
        }
      } catch {
        failure = .failed(error)
      }
      return failure
    }

    private func suppressionSummary(context: SuppressionContext, suppressed: Int) -> Entry {
      Entry(
        level: Logging.Logger.Level.info.intValue,
        levelName: Logging.Logger.Level.info.rawValue,
        timestamp: context.timestamp,
        subsystem: context.subsystem,
        category: context.category,
        message:
          "FileLogHandler admission limit — dropped \(suppressed) entries from this log site",
        metadata: nil,
        source: context.source,
        file: context.file,
        function: context.function,
        line: context.line,
        sessionID: FileLogHandler.sessionID,
        version: AppInfo.version,
        buildNumber: AppInfo.buildNumber,
        gitCommitHash: AppInfo.gitCommitHash
      )
    }

    private static func secondsBetween(
      _ start: ContinuousClock.Instant,
      _ end: ContinuousClock.Instant
    ) -> Double {
      let duration = end - start
      let components = duration.components
      return Double(components.seconds)
        + Double(components.attoseconds) / 1_000_000_000_000_000_000
    }
  }

  // MARK: - Entry

  fileprivate struct Entry: Codable {
    let level: Int
    let levelName: String
    let timestamp: Int64
    let subsystem: String
    let category: String
    var message: String
    var metadata: [String: String]?
    let source: String
    let file: String
    let function: String
    let line: UInt
    let sessionID: String
    let version: String
    let buildNumber: String
    let gitCommitHash: String
  }

  // MARK: - LogHandler

  public var metadata: Logging.Logger.Metadata = [:]
  public var metadataProvider: Logging.Logger.MetadataProvider?
  public subscript(metadataKey metadataKey: String) -> Logging.Logger.Metadata.Value? {
    get { self.metadata[metadataKey] }
    set(newValue) { self.metadata[metadataKey] = newValue }
  }
  public var logLevel: Logging.Logger.Level = .trace

  // MARK: - State

  // One handler is built per logger label; all must share one Writer per file.
  private static let writers = ThreadSafe<[URL: Writer]>([:])
  private let fileURL: URL
  private let subsystem: String
  private let category: String
  private let writer: Writer
  private let writeSynchronously: @Sendable (Logging.Logger.Level) -> Bool
  private let dateProvider: any DateProviding

  // MARK: - Initialization

  public init(
    label: String,
    fileURL: URL,
    maxFileSizeBytes: Int,
    targetFileSizeBytes: Int,
    historyPolicy: HistoryPolicy = .rolling,
    writeSynchronously: @escaping @Sendable (Logging.Logger.Level) -> Bool
  ) {
    let (subsystem, category) = LogKit.destructureLabel(from: label)
    self.fileURL = fileURL
    self.subsystem = subsystem
    self.category = category
    self.writeSynchronously = writeSynchronously
    self.dateProvider = Container.shared.dateProvider()

    self.writer = Self.writers { writers in
      if let existing = writers[fileURL] { return existing }
      let writer = Writer(
        fileURL: fileURL,
        maxFileSizeBytes: maxFileSizeBytes,
        targetFileSizeBytes: targetFileSizeBytes,
        historyPolicy: historyPolicy
      )
      writers[fileURL] = writer
      return writer
    }
  }

  // MARK: - Logging

  public func log(event: LogEvent) {
    // Capture the event time before asynchronous metadata and encoding work.
    let timestamp = Int64(dateProvider.now.timeIntervalSince1970 * 1000)
    writer.log(
      level: event.level,
      context: Writer.SuppressionContext(
        timestamp: timestamp,
        subsystem: subsystem,
        category: category,
        source: event.source,
        file: event.file,
        function: event.function,
        line: event.line
      ),
      synchronously: writeSynchronously(event.level),
      makeEntry: { self.makeEntry(from: event, timestamp: timestamp) }
    )
  }

  private func makeEntry(from event: LogEvent, timestamp: Int64) -> Entry {
    let mergedMetadata = LogKit.merge(
      handler: self.metadata,
      provider: self.metadataProvider,
      oneOff: event.metadata
    )

    return Entry(
      level: event.level.intValue,
      levelName: event.level.rawValue,
      timestamp: timestamp,
      subsystem: subsystem,
      category: category,
      message: event.message.description,
      metadata: mergedMetadata.isEmpty
        ? nil
        : Dictionary(uniqueKeysWithValues: mergedMetadata.map { ($0.key, $0.value.description) }),
      source: event.source,
      file: event.file,
      function: event.function,
      line: event.line,
      sessionID: Self.sessionID,
      version: AppInfo.version,
      buildNumber: AppInfo.buildNumber,
      gitCommitHash: AppInfo.gitCommitHash
    )
  }

  // MARK: - Reading

  public static func records(in fileURL: URL, since date: Date) throws -> Data {
    let earliest = date.timeIntervalSince1970 * 1000
    return Writer.completeRecords(in: try Data(contentsOf: fileURL)) { record in
      guard let timestamp = record["timestamp"] as? Double else { return false }
      return timestamp >= earliest
    }
  }

  // MARK: - Flush

  public static func flush(fileURL: URL) {
    writers()[fileURL]?.flush()
  }

  // Returns whether every record logged so far was handled within the timeout.
  public static func flush(fileURL: URL, timeout: DispatchTimeInterval) -> Bool {
    writers()[fileURL]?.flush(timeout: timeout) ?? true
  }

  public static func flush() {
    flush(fileURL: AppInfo.logFileURL)
    flush(fileURL: AppInfo.recentLogFileURL)
  }
}
