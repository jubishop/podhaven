// Copyright Justin Bishop, 2027

// What playback uses of AVAudioSession, which macOS lacks. Raw values are the system's own.
public enum AudioSession {
  public struct Category: Equatable, RawRepresentable, Sendable {
    public static let playback = Self(rawValue: "AVAudioSessionCategoryPlayback")

    public let rawValue: String

    public init(rawValue: String) { self.rawValue = rawValue }
  }

  public struct Mode: Equatable, RawRepresentable, Sendable {
    public static let spokenAudio = Self(rawValue: "AVAudioSessionModeSpokenAudio")

    public let rawValue: String

    public init(rawValue: String) { self.rawValue = rawValue }
  }

  public struct RouteSharingPolicy: Equatable, RawRepresentable, Sendable {
    public static let longFormAudio = Self(rawValue: 1)

    public let rawValue: UInt

    public init(rawValue: UInt) { self.rawValue = rawValue }
  }

  public struct SetActiveOptions: OptionSet, Sendable {
    public static let notifyOthersOnDeactivation = Self(rawValue: 1)

    public let rawValue: UInt

    public init(rawValue: UInt) { self.rawValue = rawValue }
  }

  public struct Port: Equatable, RawRepresentable, Sendable {
    public static let builtInReceiver = Self(rawValue: "Receiver")
    public static let builtInSpeaker = Self(rawValue: "Speaker")
    public static let carAudio = Self(rawValue: "CarAudio")

    public let rawValue: String

    public init(rawValue: String) { self.rawValue = rawValue }
  }

  public struct RouteChangeReason: Equatable, RawRepresentable, Sendable {
    public static let oldDeviceUnavailable = Self(rawValue: 2)

    public let rawValue: UInt

    public init(rawValue: UInt) { self.rawValue = rawValue }
  }

  public struct DeactivationSource: Equatable, RawRepresentable, Sendable {
    public static let app = Self(rawValue: 1)
    public static let system = Self(rawValue: 2)

    public let rawValue: Int

    public init(rawValue: Int) { self.rawValue = rawValue }
  }

  public struct InterruptionReason: Equatable, RawRepresentable, Sendable {
    public let rawValue: UInt

    public init(rawValue: UInt) { self.rawValue = rawValue }
  }

  public struct ErrorCode: Equatable, RawRepresentable, Sendable {
    public static let cannotInterruptOthers = Self(rawValue: 560_557_684)

    public let rawValue: Int

    public init(rawValue: Int) { self.rawValue = rawValue }
  }
}
