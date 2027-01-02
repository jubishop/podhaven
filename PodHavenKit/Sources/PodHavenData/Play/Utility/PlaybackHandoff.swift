// Copyright Justin Bishop, 2026

import FactoryKit
public import Foundation

// Hands one CarPlay or Siri request at a time to `PlayManager`. A request ends
// when its front end finishes it, when its work returns, at the deadline, or
// when another surface's playback request replaces it; each completion then
// runs once.
@MainActor
public final class PlaybackHandoff<Outcome> {
  public final class Request {
    public let playbackID = UUID()
    public let revision: UUID
    fileprivate var completions: [(Outcome) -> Void]
    fileprivate var work: Task<Void, Never>?
    fileprivate var deadline: Task<Void, Never>?
    fileprivate var replacement: Task<Void, Never>?

    fileprivate init(revision: UUID, completion: @escaping (Outcome) -> Void) {
      self.revision = revision
      completions = [completion]
    }

    public func join(_ completion: @escaping (Outcome) -> Void) {
      completions.append(completion)
    }

    fileprivate func finish(_ outcome: Outcome) {
      work?.cancel()
      deadline?.cancel()
      replacement?.cancel()
      work = nil
      deadline = nil
      replacement = nil
      let callbacks = completions
      completions = []
      for callback in callbacks { callback(outcome) }
    }
  }

  private static var deadline: Duration { .seconds(30) }

  @DynamicInjected(\.playManager) private var playManager
  @DynamicInjected(\.prepareForPlayback) private var prepareForPlayback
  @DynamicInjected(\.sleeper) private var sleeper
  private let failure: Outcome
  private let superseded: Outcome
  private let timedOut: Outcome
  public private(set) var request: Request?

  // `failure` completes a request that ends without its front end choosing
  // an outcome, unless one of the others says why it ended.
  public init(failure: Outcome, superseded: Outcome? = nil, timedOut: Outcome? = nil) {
    self.failure = failure
    self.superseded = superseded ?? failure
    self.timedOut = timedOut ?? failure
  }

  // Cancels any current request, then starts one bound to the current
  // playback revision.
  public func begin(
    completion: @escaping (Outcome) -> Void,
    replaced: @escaping @MainActor () -> Void = {},
    timedOut: @escaping @MainActor () -> Void
  ) -> Request {
    cancel()
    let request = Request(revision: playManager.playbackRequestRevision, completion: completion)
    self.request = request
    let changes = playManager.playbackRequests
    request.replacement = Task { [weak self, weak request] in
      for await changed in changes {
        guard !Task.isCancelled, let self, let request, self.request === request else { return }
        if changed != request.revision && changed != request.playbackID {
          finish(request, superseded)
          replaced()
          return
        }
      }
    }
    request.deadline = Task { [weak self, weak request, sleeper] in
      do { try await sleeper.sleep(for: Self.deadline) } catch { return }
      guard !Task.isCancelled, let self, let request, self.request === request else { return }
      finish(request, self.timedOut)
      timedOut()
    }
    return request
  }

  // Runs `body` once the app is ready for playback, unless the request ended
  // meanwhile, and finishes the request when `body` returns.
  public func perform(_ request: Request, _ body: @escaping @MainActor (Request) async -> Void) {
    request.work = Task { [weak self, weak request] in
      guard let self, let request else { return }
      defer { finish(request) }
      await prepareForPlayback()
      guard isCurrent(request) else { return }
      await body(request)
    }
  }

  public func isCurrent(_ request: Request) -> Bool {
    !Task.isCancelled && self.request === request
  }

  public func play(
    _ episode: PodcastEpisode,
    for request: Request
  ) async throws -> PlayManager.SelectionResult {
    try await playManager.play(episode, replacing: request.revision, requestID: request.playbackID)
  }

  public func finish(_ request: Request, _ outcome: Outcome) {
    if self.request === request { self.request = nil }
    request.finish(outcome)
  }

  public func finish(_ request: Request) {
    finish(request, failure)
  }

  public func cancel() {
    guard let request else { return }
    finish(request, superseded)
  }
}
