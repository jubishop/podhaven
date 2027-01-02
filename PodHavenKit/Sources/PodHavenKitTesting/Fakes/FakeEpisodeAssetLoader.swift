// Copyright Justin Bishop, 2025

public import AVFoundation
public import FactoryKit
public import Foundation
public import PodHavenData
public import Semaphore
import Tagged

extension Container {
  public var fakeEpisodeAssetLoader: Factory<FakeEpisodeAssetLoader> {
    Factory(self) { FakeEpisodeAssetLoader() }.scope(.cached)
  }
}

public actor FakeEpisodeAssetLoader {
  public typealias ResponseData = (Bool, CMTime)
  public typealias LoadHandler = @Sendable (URL) async throws -> ResponseData

  private var defaultHandler: LoadHandler = { _ in
    (true, CMTime.seconds(30))
  }
  private var fakeHandlers: [URL: LoadHandler] = [:]
  private var responseCounts: [URL: Int] = [:]

  // MARK: - Asset Loading

  public func loadEpisodeAsset(_ url: URL) async throws -> EpisodeAsset {
    defer { responseCounts[url, default: 0] += 1 }

    let handler = fakeHandlers[url, default: defaultHandler]
    let (isPlayable, duration) = try await handler(url)
    try Task.checkCancellation()
    return await EpisodeAsset(
      isPlayable: isPlayable,
      duration: duration,
      playerItemFactory: { FakeAVPlayerItem(url: url) }
    )
  }

  // MARK: - Test Helpers

  public func responseCount<T: RawRepresentable>(for taggedURL: T) -> Int where T.RawValue == URL {
    responseCounts[taggedURL.rawValue, default: 0]
  }

  public func setDefaultHandler(_ handler: @escaping LoadHandler) {
    defaultHandler = handler
  }

  public func respond<T: RawRepresentable>(to taggedURL: T, _ handler: @escaping LoadHandler)
  where T.RawValue == URL {
    fakeHandlers[taggedURL.rawValue] = handler
  }

  public func respond<T: RawRepresentable>(to taggedURL: T, data: ResponseData)
  where T.RawValue == URL {
    respond(to: taggedURL) { episode in data }
  }

  public func respond<T: RawRepresentable>(to taggedURL: T, error: any Error)
  where T.RawValue == URL {
    respond(to: taggedURL) { _ in throw error }
  }

  public func waitRespond<T: RawRepresentable>(
    to taggedURL: T,
    data: ResponseData = (true, CMTime.seconds(Double(Int.random(in: 1...999))))
  ) async -> AsyncSemaphore where T.RawValue == URL {
    let asyncSemaphore = AsyncSemaphore(value: 0)
    respond(to: taggedURL) { episode in
      try await asyncSemaphore.waitUnlessCancelled()
      return data
    }
    return asyncSemaphore
  }

  public func waitRespond<T: RawRepresentable>(
    to taggedURL: T,
    error: any Error
  ) async -> AsyncSemaphore where T.RawValue == URL {
    let asyncSemaphore = AsyncSemaphore(value: 0)
    respond(to: taggedURL) { episode in
      try await asyncSemaphore.waitUnlessCancelled()
      throw error
    }
    return asyncSemaphore
  }

  public func clearCustomHandler(for episode: Episode) {
    fakeHandlers.removeValue(forKey: episode.mediaURL.rawValue)
  }
}
