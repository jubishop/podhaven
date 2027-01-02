// Copyright Justin Bishop, 2025

public import FactoryKit
import Foundation
public import PodHavenData
public import PodHavenKit

extension Container {
  public var fakeAudioSession: Factory<FakeAudioSession> {
    Factory(self) { FakeAudioSession() }.scope(.cached)
  }
}

// The values that only tests name.
extension AudioSession.Category {
  static let soloAmbient = Self(rawValue: "AVAudioSessionCategorySoloAmbient")
}

extension AudioSession.Mode {
  static let `default` = Self(rawValue: "AVAudioSessionModeDefault")
}

extension AudioSession.RouteSharingPolicy {
  static let `default` = Self(rawValue: 0)
}

extension AudioSession.Port {
  public static let bluetoothA2DP = Self(rawValue: "BluetoothA2DPOutput")
  public static let bluetoothHFP = Self(rawValue: "BluetoothHFP")
}

extension AudioSession.RouteChangeReason {
  public static let newDeviceAvailable = Self(rawValue: 1)
}

public final class FakeAudioSession: AudioSessioning {
  private struct State {
    var configureCallCount = 0
    var category: AudioSession.Category = .soloAmbient
    var mode: AudioSession.Mode = .default
    var routeSharingPolicy: AudioSession.RouteSharingPolicy = .default
    var activeCalls: [Bool] = []
    var deactivationOptions: [AudioSession.SetActiveOptions] = []
    var active = false
  }

  private let state = ThreadSafe(State())

  // Each configuration attempt throws the next scripted error; attempts succeed once none remain.
  public let configurationErrors = ThreadSafe<[any Error & Sendable]>([])
  public let activationError = ThreadSafe<(any Error & Sendable)?>(nil)
  public let routeOutputs = ThreadSafe<[AudioSession.Port]>([.builtInSpeaker])

  public var configureCallCount: Int { state().configureCallCount }
  public var activeCalls: [Bool] { state().activeCalls }
  public var deactivationOptions: [AudioSession.SetActiveOptions] { state().deactivationOptions }
  public var active: Bool { state().active }

  public var category: AudioSession.Category { state().category }
  public var mode: AudioSession.Mode { state().mode }
  public var routeSharingPolicy: AudioSession.RouteSharingPolicy { state().routeSharingPolicy }
  public var isOtherAudioPlaying: Bool { false }
  public var currentRouteOutputs: [AudioSession.Port] { routeOutputs() }

  public func setCategory(
    _ category: AudioSession.Category,
    mode: AudioSession.Mode,
    policy: AudioSession.RouteSharingPolicy
  ) throws {
    state { $0.configureCallCount += 1 }
    let error: (any Error & Sendable)? = configurationErrors { errors in
      errors.isEmpty ? nil : errors.removeFirst()
    }
    if let error { throw error }
    state {
      $0.category = category
      $0.mode = mode
      $0.routeSharingPolicy = policy
    }
  }

  public func setMode(_ mode: AudioSession.Mode) throws {
    state { $0.mode = mode }
  }

  public func setActive(_ active: Bool, options: AudioSession.SetActiveOptions) throws {
    if active, let error = activationError() { throw error }
    state {
      $0.activeCalls.append(active)
      if !active { $0.deactivationOptions.append(options) }
      $0.active = active
    }
  }
}
