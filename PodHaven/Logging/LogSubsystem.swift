// Copyright Justin Bishop, 2025

import Foundation
import Logging

enum LogSubsystem {
  enum App: String, LogCategorizable {
    case appDelegate = "AppDelegate"
    case appHangReportingGate = "AppHangReportingGate"
    case appInfo = "AppInfo"
    case appLauncher = "AppLauncher"
    case assert = "Assert"
    case backgroundTask = "BackgroundTask"
    case backgroundTaskScheduler = "BackgroundTaskScheduler"
    case contentView = "ContentView"
    case defaultsStorable = "DefaultsStorable"
    case downloadManager = "DownloadManager"
    case iTunesEntityResults = "ITunesEntityResults"
    case iTunesURL = "ITunesURL"
    case launchTimeline = "LaunchTimeline"
    case main = "Main"
    case memoryWarningMonitor = "MemoryWarningMonitor"
    case metricKit = "MetricKit"
    case navigation = "Navigation"
    case problemReports = "ProblemReports"
    case processActivationDiagnostics = "ProcessActivationDiagnostics"
    case queueSpeedDiagnostics = "QueueSpeedDiagnostics"
    case sentryEventProcessor = "SentryEventProcessor"
    case sheet = "Sheet"
    case uiTesting = "UITesting"
    case userSettings = "UserSettings"

    var level: Logger.Level {
      switch self {
      case .assert: return .critical
      default: return .debug
      }
    }
  }

  enum Cache: String, LogCategorizable {
    case backgroundDelegate
    case manager
    case purger
  }

  enum CarPlay: String, LogCategorizable {
    case coordinator = "CarPlayCoordinator"
    case episodes = "CarPlayEpisodes"
    case listRows = "CarPlayListRows"
    case podcasts = "CarPlayPodcasts"
    case selection = "CarPlaySelection"
    case smartListDetail = "CarPlaySmartListDetail"
    case upNext = "CarPlayUpNext"
  }

  enum Database: String, LogCategorizable {
    case appDB
    case episode
    case observatory
    case podcast
    case recommendationRepo
    case repo
    case smartListRepo
    case queue
    case schema
    case smartListFilter = "SmartListFilter"
    case writeProbe = "WriteProbe"
  }

  enum EpisodesView: String, LogCategorizable {
    case detail
    case list
    case main
    case smartListEditor
  }

  enum Feed: String, LogCategorizable {
    case opml
    case podcast
    case refreshScheduler
    case refreshManager
  }

  enum Play: String, LogCategorizable {
    case audioInterruption = "AudioInterruption"
    case avPlayer
    case commandCenter
    case manager
    case nowPlayingInfo
    case silenceDiagnostics = "SilenceDiagnostics"
    case silenceProcessor = "SilenceProcessor"
  }

  enum PlayBar: String, LogCategorizable {
    case main
  }

  enum PodcastsView: String, LogCategorizable {
    case detail
    case list
    case main
  }

  enum SearchView: String, LogCategorizable {
    case main
    case manual
    case recommendations
  }

  enum SettingsView: String, LogCategorizable {
    case feedback
    case main
    case opml
    case tags
    case transcriptionQueue
  }

  enum Recommendations: String, LogCategorizable {
    case coordinator
    case embedding
    case engine
    case modelMeasurement
    case processor

    var level: Logger.Level {
      switch self {
      case .coordinator: return .trace
      default: return .debug
      }
    }
  }

  enum Transcription: String, LogCategorizable {
    case processor
    case queue
    case transcriber
  }

  enum NotificationService: String, LogCategorizable {
    case main
    case userNotificationManager = "UserNotificationManager"
  }

  enum ShareService: String, LogCategorizable {
    case main
  }

  enum Siri: String, LogCategorizable {
    case audioIntents = "SiriAudioIntents"
    case catalogFile = "SiriCatalogFile"
    case catalogPublication = "SiriCatalogPublication"
    case catalogPublisher = "SiriCatalogPublisher"
    case mediaIntentHandler = "SiriMediaIntentHandler"
    case playback = "SiriPlayback"
    case requests = "SiriRequests"
    case resolution = "SiriResolution"
    case resolutionDiagnostics = "SiriResolutionDiagnostics"
    case resolutionJournal = "SiriResolutionJournal"
  }

  enum State: String, LogCategorizable {
    case manager
    case shared
    case thermalPressureMonitor = "ThermalPressureMonitor"
  }

  enum UpNextView: String, LogCategorizable {
    case main
  }

  enum Widget: String, LogCategorizable {
    case bundle
    case controlCenter
    case lockScreenNowPlaying
    case nowPlaying
    case nowPlayingQueue
    case playEpisodeIntent = "PlayEpisodeIntent"
    case playPauseIntent = "PlayPauseIntent"
    case queue
    case service
    case snapshotReader
    case writer
  }

  enum ViewProtocols: String, LogCategorizable {
    case detailViewModel
    case episodeList
    case podcastList
    case managingEpisode
    case managingPodcast
  }
}
