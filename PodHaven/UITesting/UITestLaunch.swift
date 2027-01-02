// Copyright Justin Bishop, 2026

#if DEBUG
import FactoryKit
import Foundation
import Intents
import Nuke
import PodHavenData
import PodHavenKit
import UIKit

// A launch by a UI test, which sets the environment variable below. The app then starts from
// made-up data, answers its own network requests, asks for no permission, and keeps UIKit's
// animations off.
@MainActor struct UITestLaunch {
  private static let variable = "PODHAVEN_UI_TEST"

  private enum Library: String {
    case empty
    case sample
  }

  private let library: Library

  init?() {
    guard let value = ProcessInfo.processInfo.environment[Self.variable] else { return nil }
    guard let library = Library(rawValue: value) else {
      Assert.fatal("\(Self.variable) can't be \(value)")
    }
    self.library = library
  }

  // Leaves nothing of an earlier test. Logging keeps its files here, so this comes before it.
  func eraseData() {
    let fileManager = Container.shared.fileManager()
    do {
      for directory in [AppInfo.documentsDirectory, AppInfo.applicationSupportDirectory] {
        for file in try fileManager.contentsOfDirectory(at: directory) {
          try fileManager.removeItem(at: file)
        }
      }
    } catch {
      Assert.fatal("Couldn't erase the last UI test's data: \(ErrorKit.message(for: error))")
    }
    for domain in [AppInfo.bundleIdentifier, AppInfo.appGroupID] {
      UserDefaults.standard.removePersistentDomain(forName: domain)
    }
  }

  func prepare() {
    UIView.turnAnimationsOff()
    // A busy Mac can leave low-priority work waiting longer than a UI test does.
    Container.shared.taskPriority.register { { _ in nil } }
    Container.shared.siriAuthorizationStatus.register { { .denied } }
    Container.shared.userNotificationCenter.register { SampleNotificationCenter() }
    Container.shared.speechModelManager.register { SampleSpeechModels() }
    replaceNetwork()
    if library == .sample {
      do {
        try SampleLibrary.write(to: AppDB.onDiskURL)
      } catch {
        Assert.fatal("Couldn't write the sample library: \(ErrorKit.message(for: error))")
      }
    }
  }

  private func replaceNetwork() {
    let container = Container.shared
    let session = URLSession(configuration: SampleNetwork.configuration)
    container.iTunesServiceSession.register { session }
    container.podcastFeedSession.register { session }
    container.publisherTranscriptSession.register { session }

    // A background session never asks a URLProtocol.
    container.cacheManagerSession.register {
      URLSession(
        configuration: SampleNetwork.configuration,
        delegate: Container.shared.cacheBackgroundDelegate(),
        delegateQueue: nil
      )
    }

    let imagePipeline = ImagePipeline(
      configuration: ImagePipeline.Configuration(
        dataLoader: DataLoader(configuration: SampleNetwork.configuration)
      )
    )
    container.imagePipeline.register { imagePipeline }

    // AVFoundation makes requests of its own, so it gets a file instead.
    let loadEpisodeAsset = container.loadEpisodeAsset()
    let audioFile = container.fileManager().temporaryDirectory.appendingPathComponent("sample.wav")
    do {
      try SampleAudio.data.write(to: audioFile)
    } catch {
      Assert.fatal("Couldn't write the sample audio: \(ErrorKit.message(for: error))")
    }
    container.loadEpisodeAsset.register {
      { @concurrent url in try await loadEpisodeAsset(url.isFileURL ? url : audioFile) }
    }
  }
}
#endif
