// Copyright Justin Bishop, 2026

import Foundation
import Sentry
import Testing
import zlib

@testable import PodHaven

// Answers Sentry's requests in process, by host.
private final class CaptureProtocol: URLProtocol, @unchecked Sendable {
  // Takes each request's body and returns whether the request succeeds.
  static let handlers = ThreadSafe<[String: @Sendable (Data) -> Bool]>([:])

  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    var body = request.httpBody
    if body == nil, let stream = request.httpBodyStream {
      stream.open()
      defer { stream.close() }
      var data = Data()
      var buffer = [UInt8](repeating: 0, count: 4096)
      while stream.hasBytesAvailable {
        let count = stream.read(&buffer, maxLength: buffer.count)
        guard count > 0 else { break }
        data.append(contentsOf: buffer.prefix(count))
      }
      body = data
    }
    if let host = request.url?.host, let body {
      if let handler = Self.handlers[host], !handler(body) {
        client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
        return
      }
    } else {
      Issue.record("Sentry request had no host or body")
    }
    let response = HTTPURLResponse(
      url: request.url!,
      statusCode: 200,
      httpVersion: nil,
      headerFields: nil
    )!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: Data("{}".utf8))
    client?.urlProtocolDidFinishLoading(self)
  }

  override func stopLoading() {}
}

final class SentryEnvelopeCapture {
  struct Item {
    let header: [String: Any]
    let data: Data

    var type: String? { header["type"] as? String }
    var filename: String? { header["filename"] as? String }
  }

  let client: SentryClient
  private let host = UUID().uuidString.lowercased() + ".invalid"
  private let requests = ThreadSafe<[Data]>([])
  private let cache = TestFiles.uniqueURL()
  private let session: URLSession

  init(options: Sentry.Options) throws {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [CaptureProtocol.self]
    session = URLSession(configuration: configuration)
    options.urlSession = session
    options.dsn = "https://test@\(host)/1"
    options.cacheDirectoryPath = cache.path
    options.sendClientReports = false
    options.enableAutoSessionTracking = false
    CaptureProtocol.handlers[host] = { [requests] body in
      requests { $0.append(body) }
      return true
    }
    client = try #require(SentryClient(options: options))
  }

  deinit {
    nonisolated(unsafe) let client = client
    // Closing waits on Sentry's background-QoS transport, so waiting at a higher QoS inverts priority.
    DispatchQueue.global(qos: .background)
      .async { [session, host] in
        client.close()
        session.invalidateAndCancel()
        CaptureProtocol.handlers[host] = nil
      }
  }

  func items() async throws -> [Item] {
    defer { withExtendedLifetime(self) {} }
    let body: Data
    do {
      // Sentry stores the envelope before uploading it, and the upload can stall: its operation
      // queue runs at background QoS, and a connectivity drain off the transport queue can make
      // the capture's drain give up. Until a request arrives, read the cached copy instead.
      body = try await Wait.forValue { [requests, cache] in
        if let body = requests().first { return body }
        let envelopes = (FileManager.default.subpaths(atPath: cache.path) ?? [])
          .filter { $0.hasSuffix(".json") && $0.contains("/envelopes/") }
        guard let envelope = envelopes.min() else { return nil }
        return FileManager.default.contents(atPath: cache.appending(path: envelope).path)
      }
    } catch {
      let paths = FileManager.default.enumerator(atPath: cache.path)?.allObjects ?? []
      let tasks = await session.allTasks
      let taskStates = tasks.map { task in
        "state=\(task.state.rawValue) sent=\(task.countOfBytesSent) received=\(task.countOfBytesReceived) error=\(String(describing: task.error))"
      }
      Issue.record(
        "No envelope request or cached envelope for \(host); cache entries: \(paths); tasks: \(taskStates)"
      )
      throw error
    }
    return try Self.items(in: body)
  }

  static func items(in body: Data) throws -> [Item] {
    var data = body
    if body.starts(with: [0x1f, 0x8b]) {
      var stream = z_stream()
      #expect(
        inflateInit2_(&stream, MAX_WBITS + 16, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
          == Z_OK
      )
      defer { inflateEnd(&stream) }
      var decoded = Data(count: 2 * 1024 * 1024)
      let capacity = decoded.count
      let status = body.withUnsafeBytes { input in
        decoded.withUnsafeMutableBytes { output in
          stream.next_in = UnsafeMutablePointer(
            mutating: input.bindMemory(to: Bytef.self).baseAddress!
          )
          stream.avail_in = uInt(body.count)
          stream.next_out = output.bindMemory(to: Bytef.self).baseAddress!
          stream.avail_out = uInt(capacity)
          return inflate(&stream, Z_FINISH)
        }
      }
      #expect(status == Z_STREAM_END)
      decoded.count = Int(stream.total_out)
      data = decoded
    }
    var cursor = try #require(data.firstIndex(of: 0x0a)) + 1
    var items: [Item] = []
    while cursor < data.count {
      let end = try #require(data[cursor...].firstIndex(of: 0x0a))
      let header = try #require(
        JSONSerialization.jsonObject(with: data[cursor..<end]) as? [String: Any]
      )
      let length = try #require(header["length"] as? Int)
      let start = end + 1
      #expect(start + length <= data.count)
      items.append(Item(header: header, data: data.subdata(in: start..<(start + length))))
      cursor = start + length + 1
    }
    return items
  }
}

// Captures what the SDK that the app starts sends. The SDK is global to the process, so only one test
// may start it.
final class SentrySDKCapture: Sendable {
  private enum Request {
    case failed
    case sent(Data)
  }

  private let requests: AsyncStream<Request>
  private let continuation: AsyncStream<Request>.Continuation
  private let host = UUID().uuidString.lowercased() + ".invalid"
  private let online = ThreadSafe(true)
  // Outlasts a start of the SDK, as it outlasts a launch.
  private let cache = TestFiles.uniqueURL()

  init() {
    (requests, continuation) = AsyncStream.makeStream()
    CaptureProtocol.handlers[host] = { [online, continuation] body in
      let online = online()
      continuation.yield(online ? .sent(body) : .failed)
      return online
    }
  }

  func setOnline(_ isOnline: Bool) {
    online(isOnline)
  }

  func expectFailedRequest() async {
    guard case .failed = await nextRequest() else {
      Issue.record("The next Sentry request did not fail")
      return
    }
  }

  // The items of the next envelope.
  func nextItems() async throws -> [SentryEnvelopeCapture.Item] {
    guard case .sent(let body) = await nextRequest() else {
      throw TestError.unexpectedCall(type: "Sentry request", calls: ["failed"])
    }
    return try SentryEnvelopeCapture.items(in: body)
  }

  private func nextRequest() async -> Request? {
    await requests.first { _ in true }
  }

  // Sends to this capture and leaves out what would watch the test process.
  func start(_ reports: ProblemReports) {
    var configuration = AppLauncher.telemetryConfiguration
    configuration.dsn = "https://test@\(host)/1"
    var hooks = AppLauncher.telemetryHooks
    let configureOptions = hooks.configureOptions
    let cachePath = cache.path
    hooks.configureOptions = { options in
      configureOptions(options)
      let configuration = URLSessionConfiguration.ephemeral
      configuration.protocolClasses = [CaptureProtocol.self]
      options.urlSession = URLSession(configuration: configuration)
      options.cacheDirectoryPath = cachePath
      options.sendClientReports = false
      options.enableCrashHandler = false
      options.enableAppHangTracking = false
      options.enableWatchdogTerminationTracking = false
      options.enableMetricKit = false
      options.enableSwizzling = false
    }
    reports.start(configuration, hooks: hooks)
  }

  func close() {
    SentrySDK.close()
    CaptureProtocol.handlers[host] = nil
    continuation.finish()
  }
}
