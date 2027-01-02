// Copyright Justin Bishop, 2025

import Foundation
public import Logging

public enum LogSubsystem {
  public enum App: String, LogCategorizable {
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

    public var level: Logger.Level {
      switch self {
      case .assert: return .critical
      default: return .debug
      }
    }
  }

  public enum Cache: String, LogCategorizable {
    case backgroundDelegate
    case manager
    case purger
  }

  public enum CarPlay: String, LogCategorizable {
    case coordinator = "CarPlayCoordinator"
    case episodes = "CarPlayEpisodes"
    case listRows = "CarPlayListRows"
    case podcasts = "CarPlayPodcasts"
    case selection = "CarPlaySelection"
    case smartListDetail = "CarPlaySmartListDetail"
    case upNext = "CarPlayUpNext"
  }

  public enum Database: String, LogCategorizable {
    case appDB
    case episode
    case observatory
    case podcast
    case podcastDeleter
    case recommendationRepo
    case repo
    case smartListRepo
    case queue
    case schema
    case smartListFilter = "SmartListFilter"
    case writeProbe = "WriteProbe"
  }

  public enum EpisodesView: String, LogCategorizable {
    case detail
    case list
    case main
    case smartListEditor
  }

  public enum Feed: String, LogCategorizable {
    case opml
    case podcast
    case refreshScheduler
    case refreshManager
  }

  public enum Play: String, LogCategorizable {
    case audioInterruption = "AudioInterruption"
    case avPlayer
    case commandCenter
    case manager
    case nowPlayingInfo
    case silenceDiagnostics = "SilenceDiagnostics"
    case silenceProcessor = "SilenceProcessor"
  }

  public enum PlayBar: String, LogCategorizable {
    case main
  }

  public enum PodcastsView: String, LogCategorizable {
    case detail
    case list
    case main
  }

  public enum SearchView: String, LogCategorizable {
    case main
    case manual
    case recommendations
  }

  public enum SettingsView: String, LogCategorizable {
    case feedback
    case main
    case opml
    case tags
    case transcriptionQueue
  }

  public enum Recommendations: String, LogCategorizable {
    case coordinator
    case embedding
    case engine
    case modelMeasurement
    case processor

    public var level: Logger.Level {
      switch self {
      case .coordinator: return .trace
      default: return .debug
      }
    }
  }

  public enum Transcription: String, LogCategorizable {
    case processor
    case queue
    case transcriber
  }

  public enum NotificationService: String, LogCategorizable {
    case main
    case userNotificationManager = "UserNotificationManager"
  }

  public enum ShareService: String, LogCategorizable {
    case main
  }

  public enum Siri: String, LogCategorizable {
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

  public enum State: String, LogCategorizable {
    case manager
    case shared
    case thermalPressureMonitor = "ThermalPressureMonitor"
  }

  public enum UpNextView: String, LogCategorizable {
    case main
  }

  public enum Widget: String, LogCategorizable {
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

  public enum ViewProtocols: String, LogCategorizable {
    case detailViewModel
    case episodeList
    case podcastList
    case managingEpisode
    case managingPodcast
  }
}
