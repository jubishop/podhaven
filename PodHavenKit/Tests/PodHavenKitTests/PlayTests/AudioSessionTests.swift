// Copyright Justin Bishop, 2027

#if os(iOS)
import AVFoundation
import PodHavenData
import PodHavenKitTesting
import Testing

@Suite("of AudioSession")
struct AudioSessionTests {
  @Test("each value is the system's own")
  func valuesMatchSystem() {
    #expect(AudioSession.Category.playback.rawValue == AVAudioSession.Category.playback.rawValue)
    #expect(AudioSession.Mode.spokenAudio.rawValue == AVAudioSession.Mode.spokenAudio.rawValue)
    #expect(
      AudioSession.RouteSharingPolicy.longFormAudio.rawValue
        == AVAudioSession.RouteSharingPolicy.longFormAudio.rawValue
    )
    #expect(
      AudioSession.SetActiveOptions.notifyOthersOnDeactivation.rawValue
        == AVAudioSession.SetActiveOptions.notifyOthersOnDeactivation.rawValue
    )
    #expect(
      AudioSession.DeactivationSource.app.rawValue
        == AVAudioSession.DeactivationSource.app.rawValue
    )
    #expect(
      AudioSession.DeactivationSource.system.rawValue
        == AVAudioSession.DeactivationSource.system.rawValue
    )
  }

  @Test("each error code is the system's own")
  func errorCodesMatchSystem() {
    #expect(
      AudioSession.ErrorCode.cannotInterruptOthers.rawValue
        == AVAudioSession.ErrorCode.cannotInterruptOthers.rawValue
    )
    #expect(AVError.mediaServicesWereResetCode == AVError.Code.mediaServicesWereReset.rawValue)
  }

  @Test(
    "each port is the system's own",
    arguments: [
      (AudioSession.Port.bluetoothA2DP, AVAudioSession.Port.bluetoothA2DP),
      (.bluetoothHFP, .bluetoothHFP),
      (.builtInReceiver, .builtInReceiver),
      (.builtInSpeaker, .builtInSpeaker),
      (.carAudio, .carAudio),
    ]
  )
  func portsMatchSystem(port: AudioSession.Port, systemPort: AVAudioSession.Port) {
    #expect(port.rawValue == systemPort.rawValue)
  }

  @Test(
    "each route change reason is the system's own",
    arguments: [
      (AudioSession.RouteChangeReason.newDeviceAvailable, .newDeviceAvailable),
      (.oldDeviceUnavailable, .oldDeviceUnavailable),
    ] as [(AudioSession.RouteChangeReason, AVAudioSession.RouteChangeReason)]
  )
  func routeChangeReasonsMatchSystem(
    reason: AudioSession.RouteChangeReason,
    systemReason: AVAudioSession.RouteChangeReason
  ) {
    #expect(reason.rawValue == systemReason.rawValue)
  }
}
#endif
