// Copyright Justin Bishop, 2025

import Logging
import Testing

@testable import PodHaven

@Suite("of Log tests")
class LogTests {
  @Test("log enum values")
  func logEnumValues() async throws {
    let appDBEnum = LogSubsystem.Database.appDB
    #expect(appDBEnum.subsystem == "Database")
    #expect(appDBEnum.category == "appDB")
  }

  @Test("named categories keep their names and levels under their subsystem")
  func namedCategories() {
    #expect(Log.as(LogSubsystem.Play.silenceProcessor).label == "Play/SilenceProcessor")
    #expect(Log.as(LogSubsystem.App.assert).logLevel == .critical)
    #expect(Log.as(LogSubsystem.App.appLauncher).logLevel == .debug)
  }
}
