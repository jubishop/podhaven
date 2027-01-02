// Copyright Justin Bishop, 2025

public import AVFoundation
public import Foundation
public import PodHavenData

public class FakeAVPlayerItem: AVPlayableItem {
  // MARK: - Helper Classes

  private struct ObservationHandler: Sendable {
    weak var observation: NSKeyValueObservation?
    let handler: @Sendable (AVPlayerItem.Status, (any Error)?) -> Void
  }

  // MARK: - State Management

  private var statusObservations: [ObservationHandler] = []

  private var _status: AVPlayerItem.Status = .unknown {
    didSet {
      // Clean up deallocated observations and call active handlers
      statusObservations = statusObservations.compactMap { observationHandler in
        guard observationHandler.observation != nil else { return nil }
        observationHandler.handler(_status, error)
        return observationHandler
      }
    }
  }

  public private(set) var error: (any Error)?
  public let url: URL
  public init(url: URL) {
    self.url = url
  }

  // MARK: - AVPlayableItem

  public nonisolated var description: String { url.absoluteString }
  public var asset: AVAsset { AVURLAsset(url: url) }
  public var status: AVPlayerItem.Status { _status }

  public func observeStatus(
    options: NSKeyValueObservingOptions,
    changeHandler: @escaping @Sendable (AVPlayerItem.Status, (any Error)?) -> Void
  ) -> NSKeyValueObservation {
    let observation = NSObject().observe(\.description, options: []) { _, _ in }
    statusObservations.append(ObservationHandler(observation: observation, handler: changeHandler))

    if options.contains(.initial) {
      changeHandler(_status, error)
    }

    return observation
  }

  // MARK: - Testing Manipulators

  public func setStatus(_ status: AVPlayerItem.Status, error: (any Error)? = nil) {
    self.error = error
    _status = status
  }
}
