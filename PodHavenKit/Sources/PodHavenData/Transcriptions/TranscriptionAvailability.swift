// Copyright Justin Bishop, 2026

public import FactoryKit
public import Foundation
public import PodHavenKit

// MARK: - Container

extension Container {
  public var transcriptionAvailability: Factory<TranscriptionAvailability> {
    Factory(self) { TranscriptionAvailability() }.scope(.cached)
  }
}

// MARK: - TranscriptionAvailability

public struct TranscriptionAvailability: Sendable {
  @DynamicInjected(\.speechModelManager) private var speechModelManager

  public enum State: Equatable, Sendable {
    case unknown
    case available
    case unavailable
  }

  public static let locale = Locale(identifier: "en-US")

  @Broadcasted public var state: State = .unknown

  private let prepareOnce = AsyncOnce()

  fileprivate init() {}

  public var isAvailable: Bool {
    state == .available
  }

  public func prepare() async {
    await prepareOnce.run {
      let identifier = Self.locale.identifier(.bcp47)
      let supported = await self.speechModelManager.supportedLocaleIdentifiers()
      self.$state.new(supported.contains(identifier) ? .available : .unavailable)
    }
  }
}
