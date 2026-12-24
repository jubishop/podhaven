import Foundation
import Synchronization

// Decides what one start of Sentry uploads: everything, or only feedback, until the gate closes. It
// fails every upload from then on, so what Sentry would send as it closes stays on the device instead.
final class UploadGate: NSObject, URLSessionTaskDelegate {
  // Stands in for the network for each upload that may not go.
  private final class Refusal: URLProtocol {
    enum Rule { case onlyFeedback, nothing }

    // By the ID that a gate marks its session's tasks with. An open gate has none.
    static let rules = Mutex<[String: Rule]>([:])

    private static func rule(for task: URLSessionTask?) -> Rule? {
      guard let id = task?.taskDescription else { return nil }
      return rules.withLock { $0[id] }
    }

    override class func canInit(with task: URLSessionTask) -> Bool {
      switch rule(for: task) {
      case nil: false
      case .nothing: true
      case .onlyFeedback:
        task.originalRequest.flatMap(SentryEnvelope.sent).flatMap(SentryEnvelope.feedback) == nil
      }
    }

    override class func canInit(with request: URLRequest) -> Bool { false }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
      guard Self.rule(for: task) == .onlyFeedback, let url = request.url,
        let accepted = HTTPURLResponse(
          url: url,
          statusCode: 200,
          httpVersion: nil,
          headerFields: nil
        )
      else {
        client?.urlProtocol(self, didFailWithError: URLError(.cancelled))
        return
      }
      // Sentry deletes what its server accepts. A failed upload would hold up the feedback behind it.
      client?.urlProtocol(self, didReceive: accepted, cacheStoragePolicy: .notAllowed)
      client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
  }

  private struct State {
    weak var session: URLSession?
  }

  private let id = UUID().uuidString
  private let state = Mutex(State())
  // The app's own delegate, which gets every call the session makes.
  private let delegate: (any URLSessionDelegate)?

  init(onlyFeedback: Bool, delegate: (any URLSessionDelegate)?) {
    self.delegate = delegate
    super.init()
    if onlyFeedback { Refusal.rules.withLock { $0[id] = .onlyFeedback } }
  }

  // The session for Sentry to upload with, set up as the app's when it gave Sentry one.
  func session(like appSession: URLSession?) -> URLSession {
    let configuration = appSession?.configuration ?? .ephemeral
    configuration.protocolClasses = [Refusal.self] + (configuration.protocolClasses ?? [])
    let session = URLSession(
      configuration: configuration,
      delegate: self,
      delegateQueue: appSession?.delegateQueue
    )
    state.withLock { $0.session = session }
    return session
  }

  // Ends the uploads under way too. One canceled before it runs can end before Sentry queues the
  // operation that starts it, which raises an exception, so Refusal fails those as they start.
  func close() {
    Refusal.rules.withLock { $0[id] = .nothing }
    let session = state.withLock { $0.session }
    session?
      .getAllTasks { tasks in
        for task in tasks where task.state == .running { task.cancel() }
      }
  }

  // The session calls this before the task can start.
  func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
    task.taskDescription = id
    (delegate as? any URLSessionTaskDelegate)?.urlSession?(session, didCreateTask: task)
  }

  override func responds(to selector: Selector!) -> Bool {
    super.responds(to: selector) || delegate?.responds(to: selector) == true
  }

  override func forwardingTarget(for selector: Selector!) -> Any? { delegate }
}
