// Copyright Justin Bishop, 2026

import Foundation
import Logging
import PodHavenKit
import Testing

@testable import PodHaven

// Logs records to the app's log files faster than their background writers save them, so the
// newest are still queued when this returns.
enum FileLogBacklog {
  static func queue() throws -> (oldest: String, newest: String) {
    try FileManager.default.createDirectory(
      at: AppInfo.recentLogFileURL.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    let handlers = AppLauncher.fileLogHandlers(label: "PodHaven/FileLogBacklog")
    let messages = (1...50).map { "backlog record \($0) of \(UUID().uuidString)" }
    for message in messages {
      for handler in handlers { handler.log(event: event(message)) }
    }
    return (try #require(messages.first), try #require(messages.last))
  }

  static func event(_ message: String) -> LogEvent {
    LogEvent(
      level: .debug,
      message: "\(message)",
      metadata: nil,
      source: "PodHavenTests",
      file: #fileID,
      function: #function,
      line: #line
    )
  }
}
