// Copyright Justin Bishop, 2026

import Foundation
import Sentry
import Testing
import zlib

@testable import PodHaven

// Answers Sentry's requests in process, by host.
private final class CaptureProtocol: URLProtocol, @unchecked Sendable {
  // Takes each request's body and task and returns whether the request succeeds.
  static let handlers = ThreadSafe<[String: @Sendable (Data, URLSessionTask?) -> Bool]>([:])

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
      if let handler = Self.handlers[host], !handler(body, task) {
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
    CaptureProtocol.handlers[host] = { [requests] body, _ in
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
// may start it. The connection is down until the report choice first changes.
final class SentrySDKCapture: NSObject, URLSessionTaskDelegate, Sendable {
  private enum Request {
    case failed
    case sent(Data)
  }

  // A change of the report choice clears the scope after it ends Sentry's uploads and before it closes
  // Sentry, which then tries to send what waits.
  private final class ObservedScope: Scope {
    var onClear: (@Sendable () -> Void)?

    override func clear() {
      super.clear()
      onClear?()
    }
  }

  private let requests: AsyncStream<Request>
  private let continuation: AsyncStream<Request>.Continuation
  private let host = UUID().uuidString.lowercased() + ".invalid"
  private let isOnline = ThreadSafe(false)
  // Whether the connection was up as Sentry created each upload. One from before uploads ended can still
  // get here once the connection is back, and must not pass for a leak.
  private let uploads = ThreadSafe<[ObjectIdentifier: Bool]>([:])
  // Outlasts a start of the SDK, as it outlasts a launch.
  private let cache = TestFiles.uniqueURL()
  // What the SDK last started with. It starts and closes on the main thread.
  nonisolated(unsafe) private var startedOptions: Options?

  override init() {
    (requests, continuation) = AsyncStream.makeStream()
    super.init()
    CaptureProtocol.handlers[host] = { [uploads, continuation] body, task in
      guard let task, let succeeds = uploads[ObjectIdentifier(task)] else {
        Issue.record("Sentry sent a request whose creation this capture missed")
        return false
      }
      continuation.yield(succeeds ? .sent(body) : .failed)
      return succeeds
    }
  }

  func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
    uploads[ObjectIdentifier(task)] = isOnline()
  }

  func expectFailedRequest() async {
    guard case .failed = await requests.first(where: { _ in true }) else {
      Issue.record("The next Sentry request did not fail")
      return
    }
  }

  // The items of the next envelope sent that matches.
  func nextItems(
    where matches: ([SentryEnvelopeCapture.Item]) -> Bool = { _ in true }
  ) async throws -> [SentryEnvelopeCapture.Item] {
    for await case .sent(let body) in requests {
      let items = try SentryEnvelopeCapture.items(in: body)
      if matches(items) { return items }
    }
    throw CancellationError()
  }

  // Has Sentry try again to send what waits, and returns once it has.
  func retry() async {
    await withCheckedContinuation { continuation in
      // Flushing waits on Sentry's background-QoS transport, so waiting at a higher QoS inverts priority.
      DispatchQueue.global(qos: .background)
        .async {
          SentrySDK.flush(timeout: 10)
          continuation.resume()
        }
    }
  }

  // Sends to this capture and leaves out what would watch the test process.
  func start(_ reports: ProblemReports) {
    var configuration = AppLauncher.telemetryConfiguration
    configuration.dsn = "https://test@\(host)/1"
    var hooks = AppLauncher.telemetryHooks
    let configureOptions = hooks.configureOptions
    let cachePath = cache.path
    hooks.configureOptions = { [self] options in
      configureOptions(options)
      startedOptions = options
      let initialScope = options.initialScope
      options.initialScope = { [isOnline] scope in
        let scope = ObservedScope(scope: initialScope(scope))
        scope.onClear = { isOnline(true) }
        return scope
      }
      options.urlSessionDelegate = self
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

  // Ends the SDK as the app's quitting would, once it has sent what it can.
  func quit() async {
    await retry()
    closeSDK()
  }

  // Sentry closes on the main thread, where waiting for its background-QoS uploads inverts priority.
  private func closeSDK() {
    startedOptions?.shutdownTimeInterval = 0
    SentrySDK.close()
  }

  func close() {
    closeSDK()
    CaptureProtocol.handlers[host] = nil
    continuation.finish()
  }
}
