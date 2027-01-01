// Copyright Justin Bishop, 2026

import Logging
import PodHavenKit
import SwiftUI
import WidgetKit

@main
struct PodHavenWidgetBundle: WidgetBundle {
  nonisolated private static let log: Logging.Logger = {
    LoggingSystem.bootstrap { label in
      MultiplexLogHandler([
        OSLogHandler(label: label),
        FileLogHandler(
          label: label,
          fileURL: WidgetInfo.logFileURL,
          maxFileSizeBytes: WidgetInfo.logMaxFileSizeBytes,
          targetFileSizeBytes: WidgetInfo.logTargetFileSizeBytes,
          writeSynchronously: { $0 >= .critical }
        ),
        FileLogHandler(
          label: label,
          fileURL: WidgetInfo.recentLogFileURL,
          maxFileSizeBytes: WidgetInfo.recentLogMaxFileSizeBytes,
          targetFileSizeBytes: WidgetInfo.recentLogTargetFileSizeBytes,
          historyPolicy: .preservePreviousSession,
          writeSynchronously: { $0 >= .critical }
        ),
      ])
    }
    return Log.as(LogSubsystem.Widget.bundle)
  }()

  init() {
    do {
      let acknowledgment = try WidgetInfo.recordExtensionInitialization()
      Self.log.info(
        """
        PodHavenWidgetBundle initialized: extensionBuild=\(acknowledgment.buildNumber), \
        initializedAt=\(acknowledgment.initializedAt)
        """
      )
    } catch {
      Self.log.caughtError("Failed to persist extension initialization acknowledgment", error)
      Self.log.info("PodHavenWidgetBundle initialized without an acknowledgment")
    }
  }

  var body: some Widget {
    NowPlayingWidget()
    QueueWidget()
    NowPlayingQueueWidget()
    LockScreenNowPlayingWidget()
    PlayPauseControl()
    SkipForwardControl()
    SkipBackwardControl()
  }
}
