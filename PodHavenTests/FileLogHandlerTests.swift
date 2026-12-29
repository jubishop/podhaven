// Copyright Justin Bishop, 2026

import FactoryKit
import FactoryTesting
import Foundation
import Logging
import Testing

@testable import PodHaven

@Suite("of FileLogHandler tests", .container)
struct FileLogHandlerTests {
  private struct DecodedEntry: Decodable {
    let level: Int?
    let message: String
    let metadata: [String: String]?
    let file: String?
    let function: String?
    let line: UInt
    let timestamp: Int64
    let sessionID: String?
    let version: String?
    let buildNumber: String?
    let gitCommitHash: String?
  }

  private func makeHandler(
    fileURL: URL,
    maxFileSizeBytes: Int,
    targetFileSizeBytes: Int,
    synchronous: Bool = true
  ) -> FileLogHandler {
    FileLogHandler(
      label: "PodHaven/FileLogTest",
      fileURL: fileURL,
      maxFileSizeBytes: maxFileSizeBytes,
      targetFileSizeBytes: targetFileSizeBytes,
      writeSynchronously: { _ in synchronous }
    )
  }

  private func tempFileURL() -> URL {
    TestFiles.uniqueURL().appendingPathExtension("ndjson")
  }

  // A unique `line` per entry gives each its own rate-limit bucket, so the
  // writer drops nothing and the file stays deterministic.
  private func log(
    _ handler: FileLogHandler,
    message: String,
    file: String = "FileLogHandlerTests.swift",
    line: UInt
  ) {
    handler.log(
      event: LogEvent(
        level: .debug,
        message: "\(message)",
        metadata: nil,
        source: "PodHavenTests",
        file: file,
        function: "test()",
        line: line
      )
    )
  }

  // A partial line left behind by truncation fails to decode here.
  private func decodedEntries(at fileURL: URL) throws -> [DecodedEntry] {
    let decoder = JSONDecoder()
    return try String(decoding: try Data(contentsOf: fileURL), as: UTF8.self)
      .split(separator: "\n", omittingEmptySubsequences: true)
      .map { try decoder.decode(DecodedEntry.self, from: Data($0.utf8)) }
  }

  @Test("writes each entry as its own newline-delimited JSON line")
  func writesEntriesAsNewlineDelimitedJSON() throws {
    let fileURL = tempFileURL()

    let handler = makeHandler(
      fileURL: fileURL,
      maxFileSizeBytes: 10_000_000,
      targetFileSizeBytes: 5_000_000
    )

    for index in 0..<5 {
      log(handler, message: "entry-\(index)", line: UInt(index))
    }

    let entries = try decodedEntries(at: fileURL)
    #expect(entries.map(\.message) == (0..<5).map { "entry-\($0)" })
    #expect(entries.map(\.line) == (0..<5).map { UInt($0) })
  }

  @Test("retained records identify their process session and build after a relaunch")
  func retainedRecordsIdentifyTheirSessionAndBuild() throws {
    let fileURL = tempFileURL()
    let priorSession = UUID().uuidString
    let prior: [String: Any] = [
      "message": "prior process", "line": 1, "timestamp": 1,
      "sessionID": priorSession, "version": "prior-version", "buildNumber": "prior-build",
      "gitCommitHash": "prior-commit",
    ]
    var priorData = try JSONSerialization.data(withJSONObject: prior)
    priorData.append(0x0A)
    try priorData.write(to: fileURL)
    let handler = makeHandler(
      fileURL: fileURL,
      maxFileSizeBytes: 100_000,
      targetFileSizeBytes: 75_000
    )
    log(handler, message: "current process", line: 2)
    log(handler, message: "same process", line: 3)

    let entries = try decodedEntries(at: fileURL)
    #expect(entries.count == 3)
    #expect(entries[0].sessionID == priorSession)
    #expect(entries[0].buildNumber == "prior-build")
    let currentID = try #require(entries[1].sessionID)
    #expect(UUID(uuidString: currentID) != nil)
    #expect(currentID != priorSession)
    #expect(entries[2].sessionID == currentID)
    #expect(entries[1].version == AppInfo.version)
    #expect(entries[1].buildNumber == AppInfo.buildNumber)
    #expect(entries[1].gitCommitHash == AppInfo.gitCommitHash)
  }

  @Test("recent tails retain prior-session history when the new launch fills the buffer")
  func priorSessionSurvivesNewLaunchLogVolume() throws {
    let fileURL = tempFileURL()
    let priorSession = UUID().uuidString
    let prior: [String: Any] = [
      "message": "prior process", "line": 1, "timestamp": 1,
      "sessionID": priorSession, "version": "prior-version", "buildNumber": "prior-build",
      "gitCommitHash": "prior-commit",
    ]
    var priorData = try JSONSerialization.data(withJSONObject: prior)
    priorData.append(0x0A)
    try priorData.write(to: fileURL)
    let handler = FileLogHandler(
      label: "PodHaven/FileLogTest",
      fileURL: fileURL,
      maxFileSizeBytes: 10_000,
      targetFileSizeBytes: 7_500,
      historyPolicy: .preservePreviousSession,
      writeSynchronously: { _ in true }
    )
    for index in 0..<100 {
      log(handler, message: "current-\(index)", line: UInt(index))
    }
    let data = try Data(contentsOf: fileURL)
    let entries = try decodedEntries(at: fileURL)
    #expect(data.count <= 10_000)
    #expect(data.last == 0x0A)
    #expect(entries.contains { $0.sessionID == priorSession && $0.message == "prior process" })
    #expect(entries.last?.message == "current-99")
    #expect(entries.filter { $0.sessionID == priorSession }.count == 1)
  }

  @Test("prior history preparation discards a partial final write and stays bounded")
  func priorHistoryDiscardsPartialRecord() throws {
    let fileURL = tempFileURL()
    var data = Data()
    for index in 0..<100 {
      data.append(
        try JSONSerialization.data(withJSONObject: [
          "message": "prior-\(index)", "line": index, "timestamp": index,
          "sessionID": "prior-session", "buildNumber": "prior-build",
        ])
      )
      data.append(0x0A)
    }
    data.append(Data(#"{"message":"partial"#.utf8))
    try data.write(to: fileURL)
    let handler = FileLogHandler(
      label: "PodHaven/FileLogTest",
      fileURL: fileURL,
      maxFileSizeBytes: 10_000,
      targetFileSizeBytes: 7_500,
      historyPolicy: .preservePreviousSession,
      writeSynchronously: { _ in true }
    )
    let prepared = try Data(contentsOf: fileURL)
    #expect(prepared.count <= 3_750)
    #expect(prepared.last == 0x0A)
    log(handler, message: "new session", line: 101)
    let entries = try decodedEntries(at: fileURL)
    #expect(entries.contains { $0.message == "prior-99" })
    #expect(entries.last?.message == "new session")
  }

  @Test(
    "an oversized record cannot erase current-process records from configured recent tails",
    arguments: zip(
      [AppInfo.recentLogMaxFileSizeBytes, WidgetInfo.recentLogMaxFileSizeBytes],
      [AppInfo.recentLogTargetFileSizeBytes, WidgetInfo.recentLogTargetFileSizeBytes]
    )
  )
  func oversizedRecordKeepsCurrentProcessHistory(
    maxFileSizeBytes: Int,
    targetFileSizeBytes: Int
  ) throws {
    let fileURL = tempFileURL()
    let priorHistoryCap = targetFileSizeBytes / 2
    var prior = Data()
    for index in 0..<(priorHistoryCap / 100) {
      prior.append(
        try JSONSerialization.data(withJSONObject: [
          "message": "prior-\(index)", "line": index, "timestamp": index,
          "sessionID": "prior-session", "version": "prior-version",
          "buildNumber": "prior-build", "gitCommitHash": "prior-commit",
        ])
      )
      prior.append(0x0A)
    }
    try prior.write(to: fileURL)

    let handler = FileLogHandler(
      label: "PodHaven/FileLogTest",
      fileURL: fileURL,
      maxFileSizeBytes: maxFileSizeBytes,
      targetFileSizeBytes: targetFileSizeBytes,
      historyPolicy: .preservePreviousSession,
      writeSynchronously: { _ in true }
    )
    let preparedHistory = try Data(contentsOf: fileURL)
    #expect(preparedHistory.count <= priorHistoryCap)
    #expect(preparedHistory.count > priorHistoryCap - 200)

    log(handler, message: "configureLogging: starting diagnostic session", line: 1)
    log(handler, message: "Started reading MetricKit reports", line: 2)
    let oversizedMessage =
      "MetricKit crash diagnostic received "
      + String(repeating: "m", count: targetFileSizeBytes)
    handler.log(
      event: LogEvent(
        level: .notice,
        message: "\(oversizedMessage)",
        metadata: ["metricKitDiagnostic": .string(String(repeating: "d", count: maxFileSizeBytes))],
        source: "PodHavenTests",
        file: "MetricKitMonitor.swift",
        function: "emit(_:)",
        line: 3
      )
    )
    log(handler, message: "after oversized record", line: 4)

    let data = try Data(contentsOf: fileURL)
    #expect(data.count <= maxFileSizeBytes)
    #expect(data.last == 0x0A)
    #expect(data.starts(with: preparedHistory))

    let entries = try decodedEntries(at: fileURL)
    let current = entries.filter { $0.sessionID == FileLogHandler.sessionID }
    #expect(entries.count - current.count == preparedHistory.split(separator: 0x0A).count)
    #expect(current.map(\.line) == [1, 2, 3, 4])
    #expect(
      current.prefix(2).map(\.message) == [
        "configureLogging: starting diagnostic session", "Started reading MetricKit reports",
      ]
    )
    #expect(current.last?.message == "after oversized record")

    let standIn = try #require(current.first { $0.line == 3 })
    #expect(standIn.level == Logging.Logger.Level.notice.intValue)
    #expect(standIn.file == "MetricKitMonitor.swift")
    #expect(standIn.function == "emit(_:)")
    #expect(standIn.version == AppInfo.version)
    #expect(standIn.buildNumber == AppInfo.buildNumber)
    #expect(standIn.gitCommitHash == AppInfo.gitCommitHash)
    #expect(standIn.message.hasPrefix("MetricKit crash diagnostic received m"))
    #expect(standIn.message.hasSuffix("…"))
    #expect(oversizedMessage.hasPrefix(standIn.message.dropLast()))
    let originalBytes = try #require(standIn.metadata?["fileLog.originalRecordBytes"])
    #expect(try #require(Int(originalBytes)) > maxFileSizeBytes + targetFileSizeBytes)
    #expect(standIn.metadata?["metricKitDiagnostic"] == nil)
  }

  @Test("full rolling logs keep records too large for the recent tails verbatim")
  func fullRollingLogKeepsOversizedRecordsVerbatim() throws {
    let fileURL = tempFileURL()
    let handler = makeHandler(
      fileURL: fileURL,
      maxFileSizeBytes: AppInfo.logMaxFileSizeBytes,
      targetFileSizeBytes: AppInfo.logTargetFileSizeBytes
    )
    let diagnostic = String(repeating: "d", count: AppInfo.recentLogMaxFileSizeBytes * 2)

    handler.log(
      event: LogEvent(
        level: .notice,
        message: "MetricKit crash diagnostic received",
        metadata: ["metricKitDiagnostic": .string(diagnostic)],
        source: "PodHavenTests",
        file: "MetricKitMonitor.swift",
        function: "emit(_:)",
        line: 1
      )
    )

    let entries = try decodedEntries(at: fileURL)
    #expect(entries.map(\.message) == ["MetricKit crash diagnostic received"])
    #expect(entries.first?.metadata == ["metricKitDiagnostic": diagnostic])
  }

  @Test("truncation keeps whole JSON lines and keeps appending to the live file")
  func truncationKeepsWholeLinesAndKeepsAppending() throws {
    let fileURL = tempFileURL()

    // targetFileSizeBytes is well above the 64 KB read window, so each
    // truncation streams its surviving tail across several windows.
    let maxFileSizeBytes = 200_000
    let handler = makeHandler(
      fileURL: fileURL,
      maxFileSizeBytes: maxFileSizeBytes,
      targetFileSizeBytes: 130_000
    )

    let written = 1_000
    let padding = String(repeating: "x", count: 120)
    for index in 0..<written {
      log(
        handler,
        message: "entry-\(String(format: "%04d", index))-\(padding)",
        line: UInt(index)
      )
    }

    let fileSize = try Data(contentsOf: fileURL).count
    #expect(fileSize <= maxFileSizeBytes)

    let entries = try decodedEntries(at: fileURL)
    #expect(!entries.isEmpty)
    #expect(entries.count < written)

    // Truncation drops a whole prefix, so survivors are a contiguous suffix
    // ending at the final write — a gap would mean a write missed the live file.
    let firstIndex = try #require(entries.first.map { Int($0.line) })
    #expect(entries.map { Int($0.line) } == Array(firstIndex..<written))
    #expect(entries.last?.message == "entry-\(String(format: "%04d", written - 1))-\(padding)")
  }

  @Test("a log's records since a time leave out older ones and one cut off mid-write")
  func recordsSinceTime() throws {
    let fileURL = tempFileURL()
    try Data(
      """
      {"message":"older","timestamp":1999}
      {"message":"undated"}
      {"message":"same","timestamp":2000}
      {"message":"newer","timestamp":2001}
      {"message":"cut off","timest
      """
      .utf8
    )
    .write(to: fileURL)

    let records = try FileLogHandler.records(in: fileURL, since: Date(timeIntervalSince1970: 2))

    #expect(
      String(decoding: records, as: UTF8.self)
        == """
        {"message":"same","timestamp":2000}
        {"message":"newer","timestamp":2001}

        """
    )
  }

  @Test("configured recent log tails stay within bounds and contain complete records")
  func configuredRecentLogTailsStayWithinBounds() throws {
    #expect(
      AppInfo.recentLogMaxFileSizeBytes + WidgetInfo.recentLogMaxFileSizeBytes == 160 * 1024
    )
    let configurations = [
      (
        maxFileSizeBytes: AppInfo.recentLogMaxFileSizeBytes,
        targetFileSizeBytes: AppInfo.recentLogTargetFileSizeBytes
      ),
      (
        maxFileSizeBytes: WidgetInfo.recentLogMaxFileSizeBytes,
        targetFileSizeBytes: WidgetInfo.recentLogTargetFileSizeBytes
      ),
    ]
    for configuration in configurations {
      let fileURL = tempFileURL()
      let handler = makeHandler(
        fileURL: fileURL,
        maxFileSizeBytes: configuration.maxFileSizeBytes,
        targetFileSizeBytes: configuration.targetFileSizeBytes
      )

      let written = 1_000
      let padding = String(repeating: "x", count: 180)
      for index in 0..<written {
        log(handler, message: "entry-\(index)-\(padding)", line: UInt(index))
      }

      let data = try Data(contentsOf: fileURL)
      #expect(data.count <= configuration.maxFileSizeBytes)
      #expect(data.last == 0x0A)

      let entries = try decodedEntries(at: fileURL)
      let firstIndex = try #require(entries.first.map { Int($0.line) })
      #expect(entries.map { Int($0.line) } == Array(firstIndex..<written))
      #expect(entries.last?.line == UInt(written - 1))
    }
  }

  @Test("configured full log buffers use the production size budgets")
  func configuredFullLogBuffersUseProductionSizeBudgets() {
    #expect(AppInfo.logMaxFileSizeBytes == 4_000_000)
    #expect(AppInfo.logTargetFileSizeBytes == 3_000_000)
    #expect(WidgetInfo.logMaxFileSizeBytes == 600_000)
    #expect(WidgetInfo.logTargetFileSizeBytes == 450_000)
    #expect(AppInfo.logTargetFileSizeBytes * 4 == AppInfo.logMaxFileSizeBytes * 3)
    #expect(WidgetInfo.logTargetFileSizeBytes * 4 == WidgetInfo.logMaxFileSizeBytes * 3)
  }

  @Test("truncation finds the cut boundary when an entry exceeds the read window")
  func truncationFindsBoundaryWhenEntryExceedsReadWindow() throws {
    let fileURL = tempFileURL()

    let handler = makeHandler(
      fileURL: fileURL,
      maxFileSizeBytes: 150_000,
      targetFileSizeBytes: 100_000
    )

    // One entry far larger than the 64 KB read window: the truncation scan
    // must cross several windows to find its terminating newline. The giant
    // entry alone overflows the cap, so it is truncated away whole.
    log(handler, message: String(repeating: "z", count: 200_000), line: 0)

    for index in 1...40 {
      log(handler, message: "post-\(index)", line: UInt(index))
    }

    let entries = try decodedEntries(at: fileURL)
    #expect(entries.map(\.message) == (1...40).map { "post-\($0)" })
  }

  @Test("critical logs bypass rate limit at a throttled site")
  func criticalBypassesRateLimitAtThrottledSite() throws {
    let fileURL = tempFileURL()

    Container.shared.fakeContinuousClock().freeze()

    let handler = makeHandler(
      fileURL: fileURL,
      maxFileSizeBytes: 10_000_000,
      targetFileSizeBytes: 5_000_000
    )

    for _ in 0..<350 {
      log(handler, message: "storm", line: 1)
    }

    handler.log(
      event: LogEvent(
        level: .critical,
        message: "critical-after-storm",
        metadata: nil,
        source: "PodHavenTests",
        file: "FileLogHandlerTests.swift",
        function: "test()",
        line: 1
      )
    )

    let entries = try decodedEntries(at: fileURL)
    let suppressionMessage =
      "FileLogHandler admission limit — dropped 300 entries from this log site"
    #expect(entries.count == 52)
    #expect(entries.filter { $0.message == "storm" }.count == 50)
    #expect(entries.contains { $0.message == suppressionMessage })
    #expect(entries.contains { $0.message == "critical-after-storm" })
  }

  @Test("rate limit drops repeated entries at one site after the burst is spent")
  func rateLimitDropsRepeatedEntries() throws {
    let fileURL = tempFileURL()

    Container.shared.fakeContinuousClock().freeze()

    let handler = makeHandler(
      fileURL: fileURL,
      maxFileSizeBytes: 10_000_000,
      targetFileSizeBytes: 5_000_000
    )

    for _ in 0..<350 {
      log(handler, message: "storm", line: 1)
    }

    let entries = try decodedEntries(at: fileURL)
    #expect(entries.count == 50)
    #expect(entries.allSatisfy { $0.message == "storm" })
    #expect(entries.allSatisfy { $0.line == 1 })
  }

  @Test("rate limit emits a suppression summary when a throttled site resumes")
  func rateLimitEmitsSuppressionSummaryAfterRefill() throws {
    let fileURL = tempFileURL()

    let fakeClock = Container.shared.fakeContinuousClock()
    fakeClock.freeze()

    let handler = makeHandler(
      fileURL: fileURL,
      maxFileSizeBytes: 10_000_000,
      targetFileSizeBytes: 5_000_000
    )

    for _ in 0..<350 {
      log(handler, message: "storm", line: 1)
    }

    fakeClock.advance(by: .seconds(1))
    log(handler, message: "after-refill", line: 1)

    let entries = try decodedEntries(at: fileURL)
    #expect(
      entries.contains {
        $0.message
          == "FileLogHandler admission limit — dropped 300 entries from this log site"
      }
    )
    #expect(entries.last?.message == "after-refill")
  }

  @Test("flush emits pending suppression summaries for quiet throttled sites")
  func flushEmitsPendingSuppressionSummary() throws {
    let fileURL = tempFileURL()

    Container.shared.fakeContinuousClock().freeze()

    let handler = makeHandler(
      fileURL: fileURL,
      maxFileSizeBytes: 10_000_000,
      targetFileSizeBytes: 5_000_000
    )

    for _ in 0..<350 {
      log(handler, message: "storm", line: 1)
    }

    FileLogHandler.flush(fileURL: fileURL)

    let entries = try decodedEntries(at: fileURL)
    #expect(entries.count == 51)
    #expect(entries.filter { $0.message == "storm" }.count == 50)
    #expect(
      entries.contains {
        $0.message
          == "FileLogHandler admission limit — dropped 300 entries from this log site"
      }
    )
  }

  @Test("rate limit bounds total volume across many distinct log sites")
  func rateLimitBoundsManyDistinctSites() throws {
    let fileURL = tempFileURL()

    Container.shared.fakeContinuousClock().freeze()

    let handler = makeHandler(
      fileURL: fileURL,
      maxFileSizeBytes: 10_000_000,
      targetFileSizeBytes: 5_000_000
    )

    let siteCount = 200
    let logsPerSite = 100
    for line in 1...siteCount {
      for _ in 0..<logsPerSite {
        log(handler, message: "storm-\(line)", line: UInt(line))
      }
    }
    FileLogHandler.flush(fileURL: fileURL)

    let entries = try decodedEntries(at: fileURL)
    #expect(entries.count == siteCount * 51)
    for sampleLine in [1, 50, 100, 150, 200] {
      #expect(entries.filter { $0.message == "storm-\(sampleLine)" }.count == 50)
    }
  }

  @Test("two handlers for the same file share one writer and rate limit bucket")
  func twoHandlersShareWriterPerFileURL() throws {
    let fileURL = tempFileURL()

    Container.shared.fakeContinuousClock().freeze()

    let handlerA = makeHandler(
      fileURL: fileURL,
      maxFileSizeBytes: 10_000_000,
      targetFileSizeBytes: 5_000_000
    )
    let handlerB = makeHandler(
      fileURL: fileURL,
      maxFileSizeBytes: 10_000_000,
      targetFileSizeBytes: 5_000_000
    )

    for _ in 0..<200 {
      log(handlerA, message: "storm", line: 1)
      log(handlerB, message: "storm", line: 1)
    }
    FileLogHandler.flush(fileURL: fileURL)

    let entries = try decodedEntries(at: fileURL)
    #expect(entries.filter { $0.message == "storm" }.count == 50)
    #expect(
      entries.contains {
        $0.message
          == "FileLogHandler admission limit — dropped 350 entries from this log site"
      }
    )
  }

  @Test("rate limit is keyed per (file, line) — different files do not interfere")
  func rateLimitIsKeyedPerFile() throws {
    let fileURL = tempFileURL()

    Container.shared.fakeContinuousClock().freeze()

    let handler = makeHandler(
      fileURL: fileURL,
      maxFileSizeBytes: 10_000_000,
      targetFileSizeBytes: 5_000_000
    )

    for _ in 0..<200 { log(handler, message: "site-a", file: "A.swift", line: 1) }
    for _ in 0..<200 { log(handler, message: "site-b", file: "B.swift", line: 1) }

    let entries = try decodedEntries(at: fileURL)
    #expect(entries.filter { $0.message == "site-a" }.count == 50)
    #expect(entries.filter { $0.message == "site-b" }.count == 50)
  }

  @Test("rate limit is keyed per (file, line) — different lines do not interfere")
  func rateLimitIsKeyedPerSite() throws {
    let fileURL = tempFileURL()

    Container.shared.fakeContinuousClock().freeze()

    let handler = makeHandler(
      fileURL: fileURL,
      maxFileSizeBytes: 10_000_000,
      targetFileSizeBytes: 5_000_000
    )

    for _ in 0..<200 { log(handler, message: "site-1", line: 1) }
    for _ in 0..<200 { log(handler, message: "site-2", line: 2) }

    let entries = try decodedEntries(at: fileURL)
    #expect(entries.filter { $0.line == 1 }.count == 50)
    #expect(entries.filter { $0.line == 2 }.count == 50)
  }

  @Test("truncation forces cut when no newline exists from cut point to EOF")
  func truncationForcesCutWithoutNewlineBoundary() throws {
    let fileURL = tempFileURL()

    let maxFileSizeBytes = 50_000
    let targetFileSizeBytes = 30_000

    var data = Data()
    let padding = String(repeating: "a", count: 80)
    for index in 0..<400 {
      let line = "{\"message\":\"entry-\(index)-\(padding)\",\"line\":\(index)}\n"
      data.append(Data(line.utf8))
    }
    data.append(Data(repeating: 0x78, count: 25_000))

    try data.write(to: fileURL)

    let handler = makeHandler(
      fileURL: fileURL,
      maxFileSizeBytes: maxFileSizeBytes,
      targetFileSizeBytes: targetFileSizeBytes
    )
    log(handler, message: "trigger-truncate", line: 999)

    let fileSize = try Data(contentsOf: fileURL).count
    #expect(fileSize <= maxFileSizeBytes)

    let lines = String(decoding: try Data(contentsOf: fileURL), as: UTF8.self)
      .split(separator: "\n", omittingEmptySubsequences: true)
    #expect(lines.contains { $0.contains("trigger-truncate") })
  }

  @Test("a starting writer removes its own and legacy truncation leftovers, not another log's")
  func startingWriterRemovesItsTruncationLeftovers() throws {
    let directory = TestFiles.uniqueURL()
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let fileURL = directory.appendingPathComponent("log.ndjson")
    let ownLeftover = directory.appendingPathComponent("log.ndjson.truncate-\(UUID().uuidString)")
    let legacyLeftover = directory.appendingPathComponent("truncate-\(UUID().uuidString)")
    let otherLogInFlight = directory.appendingPathComponent(
      "recent-log.ndjson.truncate-\(UUID().uuidString)"
    )
    let unrelated = directory.appendingPathComponent("truncate-notes")
    for url in [ownLeftover, legacyLeftover, otherLogInFlight, unrelated] {
      try Data("partial".utf8).write(to: url)
    }

    let handler = makeHandler(
      fileURL: fileURL,
      maxFileSizeBytes: 100_000,
      targetFileSizeBytes: 75_000
    )
    log(handler, message: "started", line: 1)

    #expect(!FileManager.default.fileExists(atPath: ownLeftover.path))
    #expect(!FileManager.default.fileExists(atPath: legacyLeftover.path))
    #expect(FileManager.default.fileExists(atPath: otherLogInFlight.path))
    #expect(FileManager.default.fileExists(atPath: unrelated.path))
    #expect(try decodedEntries(at: fileURL).map(\.message) == ["started"])
  }

  @Test("async writes are timestamped at log-call time, not when the queue drains")
  func asyncWriteTimestampsAtCallTime() throws {
    let fileURL = tempFileURL()

    let fakeDate = Container.shared.fakeDate()
    fakeDate.freeze(at: Date(timeIntervalSince1970: 1_000))

    let handler = makeHandler(
      fileURL: fileURL,
      maxFileSizeBytes: 10_000_000,
      targetFileSizeBytes: 5_000_000,
      synchronous: false
    )

    log(handler, message: "deferred", line: 1)
    // The writer queue drains during flush(); advancing the wall clock first
    // proves the entry is stamped when log() was called (1_000), not when the
    // entry is later built on the queue (2_000).
    fakeDate.freeze(at: Date(timeIntervalSince1970: 2_000))
    FileLogHandler.flush(fileURL: fileURL)

    let entries = try decodedEntries(at: fileURL)
    #expect(entries.count == 1)
    #expect(entries.first?.timestamp == 1_000_000)
  }

  @Test("asynchronous writes reach the file once flushed")
  func asynchronousWritesReachFileOnceFlushed() throws {
    let fileURL = tempFileURL()

    let handler = makeHandler(
      fileURL: fileURL,
      maxFileSizeBytes: 10_000_000,
      targetFileSizeBytes: 5_000_000,
      synchronous: false
    )

    for index in 0..<10 {
      log(handler, message: "entry-\(index)", line: UInt(index))
    }
    FileLogHandler.flush(fileURL: fileURL)
    for index in 10..<20 {
      log(handler, message: "entry-\(index)", line: UInt(index))
    }
    FileLogHandler.flush(fileURL: fileURL)

    let entries = try decodedEntries(at: fileURL)
    #expect(entries.map(\.message) == (0..<20).map { "entry-\($0)" })
  }

  @Test("async truncation completes after scoped flush without blocking")
  func asyncTruncationCompletesAfterScopedFlush() throws {
    let fileURL = tempFileURL()

    let maxFileSizeBytes = 200_000
    let handler = makeHandler(
      fileURL: fileURL,
      maxFileSizeBytes: maxFileSizeBytes,
      targetFileSizeBytes: 130_000,
      synchronous: false
    )

    let written = 1_000
    let padding = String(repeating: "x", count: 120)
    for index in 0..<written {
      log(
        handler,
        message: "entry-\(String(format: "%04d", index))-\(padding)",
        line: UInt(index)
      )
      if index.isMultiple(of: 128) { FileLogHandler.flush(fileURL: fileURL) }
    }
    FileLogHandler.flush(fileURL: fileURL)

    let fileSize = try Data(contentsOf: fileURL).count
    #expect(fileSize <= maxFileSizeBytes)

    let entries = try decodedEntries(at: fileURL)
    #expect(!entries.isEmpty)
    #expect(entries.count < written)

    let firstIndex = try #require(entries.first.map { Int($0.line) })
    #expect(entries.map { Int($0.line) } == Array(firstIndex..<written))
    #expect(entries.last?.message == "entry-\(String(format: "%04d", written - 1))-\(padding)")
  }
}
