// Copyright Justin Bishop, 2025

import Foundation
import Logging
import PodHavenKit
import Sentry
import System

struct CrashReportHandler: LogHandler {
  public var metadata: Logger.Metadata = [:]
  public var metadataProvider: Logger.MetadataProvider?
  public subscript(metadataKey metadataKey: String) -> Logger.Metadata.Value? {
    get { self.metadata[metadataKey] }
    set(newValue) { self.metadata[metadataKey] = newValue }
  }
  public var logLevel: Logger.Level {
    get { .critical }
    set {}  // Ignore
  }

  private let category: String
  private let subsystem: String

  init(label: String) {
    (subsystem, category) = LogKit.destructureLabel(from: label)
  }

  public func log(event: LogEvent) {
    SentrySDK.capture(message: event.message.description)
    SentrySDK.flush(timeout: 2)
  }
}
