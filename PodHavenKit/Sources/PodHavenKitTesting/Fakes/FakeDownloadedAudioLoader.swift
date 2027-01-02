// Copyright Justin Bishop, 2027

public import CoreMedia
public import FactoryKit
public import Foundation
public import PodHavenData

extension Container {
  public var fakeDownloadedAudioLoader: Factory<FakeDownloadedAudioLoader> {
    Factory(self) { FakeDownloadedAudioLoader() }.scope(.cached)
  }
}

// Answers for every downloaded file, which the cache checks under a name no test can know ahead.
public actor FakeDownloadedAudioLoader {
  public typealias LoadHandler =
    @Sendable (URL) async throws -> (isPlayable: Bool, duration: CMTime)

  private var handler: LoadHandler = { _ in (true, .seconds(30)) }

  public func load(_ url: URL) async throws -> DownloadedAudio {
    let (isPlayable, duration) = try await handler(url)
    try Task.checkCancellation()
    return DownloadedAudio(isPlayable: isPlayable, duration: duration)
  }

  public func setHandler(_ handler: @escaping LoadHandler) {
    self.handler = handler
  }
}
