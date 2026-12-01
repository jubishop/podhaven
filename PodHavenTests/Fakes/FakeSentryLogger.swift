// Copyright Justin Bishop, 2026

import FactoryKit

@testable import PodHaven

extension Container {
  var fakeSentrySDK: Factory<FakeSentrySDK> {
    Factory(self) { FakeSentrySDK() }.scope(.cached)
  }
}

// Mirrors `SentrySDK.logger`, which reads the current hub's logger: starting the SDK replaces
// the placeholder hub that served logs before.
final class FakeSentrySDK {
  private(set) var logger = FakeSentryLogger()

  func start() {
    logger = FakeSentryLogger()
  }
}

final class FakeSentryLogger: SentryLogEmitting {
  struct Record {
    let severity: String
    let body: String
    let attributes: [String: Any]
  }
  private(set) var records: [Record] = []

  func trace(_ body: String, attributes: [String: Any]) {
    records.append(Record(severity: "trace", body: body, attributes: attributes))
  }
  func debug(_ body: String, attributes: [String: Any]) {
    records.append(Record(severity: "debug", body: body, attributes: attributes))
  }
  func info(_ body: String, attributes: [String: Any]) {
    records.append(Record(severity: "info", body: body, attributes: attributes))
  }
  func warn(_ body: String, attributes: [String: Any]) {
    records.append(Record(severity: "warning", body: body, attributes: attributes))
  }
  func error(_ body: String, attributes: [String: Any]) {
    records.append(Record(severity: "error", body: body, attributes: attributes))
  }
  func fatal(_ body: String, attributes: [String: Any]) {
    records.append(Record(severity: "fatal", body: body, attributes: attributes))
  }
}
