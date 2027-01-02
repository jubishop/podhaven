// Copyright Justin Bishop, 2026

public import FactoryKit
public import PodHavenData

extension Container {
  public var fakeSentrySDK: Factory<FakeSentrySDK> {
    Factory(self) { FakeSentrySDK() }.scope(.cached)
  }
}

// Mirrors `SentrySDK.logger`, which reads the current hub's logger: starting the SDK replaces
// the placeholder hub that served logs before.
public final class FakeSentrySDK {
  public private(set) var logger = FakeSentryLogger()

  package func start() {
    logger = FakeSentryLogger()
  }

  // The fields of each Siri request record sent.
  public var siriRequests: [[String: String]] {
    logger.records
      .filter { $0.body.hasPrefix("siriRequest ") }
      .map { record in
        let fields = record.body.split(separator: " ").dropFirst()
          .map { $0.split(separator: "=", maxSplits: 1).map(String.init) }
        return Dictionary(uniqueKeysWithValues: fields.map { ($0[0], $0.count > 1 ? $0[1] : "") })
      }
  }
}

public final class FakeSentryLogger: SentryLogEmitting {
  public struct Record {
    public let severity: String
    public let body: String
    public let attributes: [String: Any]
  }
  public private(set) var records: [Record] = []

  public func trace(_ body: String, attributes: [String: Any]) {
    records.append(Record(severity: "trace", body: body, attributes: attributes))
  }
  public func debug(_ body: String, attributes: [String: Any]) {
    records.append(Record(severity: "debug", body: body, attributes: attributes))
  }
  public func info(_ body: String, attributes: [String: Any]) {
    records.append(Record(severity: "info", body: body, attributes: attributes))
  }
  public func warn(_ body: String, attributes: [String: Any]) {
    records.append(Record(severity: "warning", body: body, attributes: attributes))
  }
  public func error(_ body: String, attributes: [String: Any]) {
    records.append(Record(severity: "error", body: body, attributes: attributes))
  }
  public func fatal(_ body: String, attributes: [String: Any]) {
    records.append(Record(severity: "fatal", body: body, attributes: attributes))
  }
}
