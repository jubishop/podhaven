// Copyright Justin Bishop, 2025

public import FactoryKit
import Logging
public import Observation
import PodHavenKit
public import Tagged

extension Container {
  @MainActor public var navigation: Factory<Navigation> {
    Factory(self) { Navigation() }.scope(.cached)
  }
}

@Observable @MainActor public class Navigation {
  @ObservationIgnored @DynamicInjected(\.sheet) private var sheet

  @MainActor @Observable
  public class PathManager {
    // Editing ends before the change begins: a view that updated during the change, as ending
    // editing can make it do, would keep the old path.
    public var path: [Destination] {
      get { screens }
      set {
        Navigation.endEditing(before: newValue, replaces: screens)
        screens = newValue
      }
    }

    private var screens: [Destination] = [] {
      didSet {
        if screens.count < oldValue.count {
          Self.log.debug("Path popped: \(oldValue.count) → \(screens.count)")
        }
      }
    }

    private static let log = Log.as(LogSubsystem.App.navigation)

    fileprivate init() {}
  }

  // iOS can deadlock when a keyboard comes back during a transition. Call as a navigation stack's
  // path is written: by the time a view sees the change, a tapped link has already pushed its
  // screen. A pop, which only removes screens, keeps editing.
  public static func endEditing<Screen: Equatable>(
    before path: [Screen],
    replaces oldPath: [Screen]
  ) {
    guard !oldPath.starts(with: path) else { return }
    Container.shared.endEditing()()
  }

  private static let log = Log.as(LogSubsystem.App.navigation)

  fileprivate init() {}

  // MARK: - Tab Management

  public enum Tab: Sendable {
    case settings, search, upNext, episodes, podcasts
  }

  public var currentTab: Tab = .upNext {
    didSet {
      if currentTab == oldValue {
        Self.log.debug("Tab re-selected: \(currentTab)")
      } else {
        Self.log.debug("Tab changed: \(oldValue) → \(currentTab)")
      }
    }
  }

  // MARK: - Unified Navigation Destination

  public enum Destination: Hashable {
    // Settings destinations
    case settingsSection(SettingsSection)

    // Episodes destinations
    case smartList(SmartList.ID)

    // Podcasts destinations
    case podcastsViewType(PodcastsViewType)

    // Universal destinations
    case podcast(DisplayedPodcast)
    case episode(DisplayedEpisode, startTime: Int?)
    case listedPodcast(ListedPodcast)
    case listedEpisode(ListedEpisode, similarityScore: Float?)
    case unsavedPodcastSeries(UnsavedPodcastSeries)
    case searchDiscovery(SearchDiscoveryListViewModel)

    public static func episode(_ episode: DisplayedEpisode) -> Destination {
      .episode(episode, startTime: nil)
    }

    public static func listedEpisode(_ listedEpisode: ListedEpisode) -> Destination {
      .listedEpisode(listedEpisode, similarityScore: nil)
    }
  }

  public enum SettingsSection: Sendable {
    case opml
    case tags
    case swipeActions
    case transcriptionQueue
    case feedback
  }

  public enum PodcastsViewType: Hashable, Sendable {
    case subscribed
    case unsubscribed
    case untagged
    case tag(Tag.ID)
    case freshnessCadence(FreshnessCadence)
    case queueOnTop
    case queueOnBottom
    case autoCache
    case autoSave
    case notifyNewEpisodes

    // Fixed icon for the built-in list types. `.tag` uses the tag's own
    // user-chosen icon, supplied by callers, so its value here is a fallback.
    public var icon: LucideIcon {
      switch self {
      case .subscribed: .circleCheck
      case .unsubscribed: .circleX
      case .untagged: .inbox
      case .tag: .tag
      case .freshnessCadence(let cadence): cadence.icon
      case .queueOnTop: .arrowUpToLine
      case .queueOnBottom: .arrowDownToLine
      case .autoCache: .download
      case .autoSave: .bookmark
      case .notifyNewEpisodes: .bell
      }
    }
  }

  // MARK: - Settings

  public let settings = PathManager()

  // MARK: - Settings Navigation

  public func showOPMLImport() {
    Self.log.debug("Showing OPML import")

    sheet.dismiss()
    settings.path = [.settingsSection(.opml)]
    currentTab = .settings
  }

  public func showTagsSettings() {
    Self.log.debug("Showing tags settings")

    sheet.dismiss()
    settings.path = [.settingsSection(.tags)]
    currentTab = .settings
  }

  public func showFeedback() {
    Self.log.debug("Showing feedback")

    sheet.dismiss()
    settings.path = [.settingsSection(.feedback)]
    currentTab = .settings
  }

  // MARK: - Search

  public let search = PathManager()

  // MARK: - Search Navigation

  public func showSharedUnsavedPodcastSeries(_ unsavedPodcastSeries: UnsavedPodcastSeries) {
    Self.log.debug("Showing searched unsaved series: \(unsavedPodcastSeries.toString)")

    sheet.dismiss()
    search.path = [.unsavedPodcastSeries(unsavedPodcastSeries)]
    currentTab = .search
  }

  public func showSearchDiscovery(viewModel: SearchDiscoveryListViewModel) {
    Self.log.debug("Showing search discovery list: \(viewModel.source)")

    sheet.dismiss()
    search.path.append(.searchDiscovery(viewModel))
    currentTab = .search
  }

  public func showSharedEpisode(
    unsavedPodcastSeries: UnsavedPodcastSeries,
    unsavedEpisode: UnsavedEpisode,
    startTime: Int? = nil
  ) {
    Self.log.debug("Showing searched episode: \(unsavedEpisode.toString)")

    sheet.dismiss()
    search.path = [
      .unsavedPodcastSeries(unsavedPodcastSeries),
      .episode(
        DisplayedEpisode(
          UnsavedPodcastEpisode(
            unsavedPodcast: unsavedPodcastSeries.unsavedPodcast,
            unsavedEpisode: unsavedEpisode
          )
        ),
        startTime: startTime
      ),
    ]
    currentTab = .search
  }

  // MARK: - UpNext

  public let upNext = PathManager()

  // MARK: - UpNext Navigation

  public func showUpNext() {
    Self.log.debug("Showing up next")

    sheet.dismiss()
    currentTab = .upNext
  }

  public func dismiss(from tab: Tab? = nil) {
    let targetTab = tab ?? currentTab
    let targetPath: [Destination] =
      switch targetTab {
      case .settings: settings.path
      case .search: search.path
      case .upNext: upNext.path
      case .episodes: episodes.path
      case .podcasts: podcasts.path
      }
    Self.log.debug(
      """
      Dismissing current navigation destination from \(targetTab) \
      with sheetPresented: \(sheet.config != nil), path: \(targetPath)
      """
    )

    if sheet.config != nil {
      sheet.dismiss()
      return
    }

    // Episodes and podcasts tabs always have a root destination entry,
    // so we guard count > 1 to preserve it.
    switch targetTab {
    case .settings:
      guard !settings.path.isEmpty else { return }
      settings.path.removeLast()
    case .search:
      guard !search.path.isEmpty else { return }
      search.path.removeLast()
    case .upNext:
      guard !upNext.path.isEmpty else { return }
      upNext.path.removeLast()
    case .episodes:
      guard episodes.path.count > 1 else { return }
      episodes.path.removeLast()
    case .podcasts:
      guard podcasts.path.count > 1 else { return }
      podcasts.path.removeLast()
    }
  }

  // MARK: - Now Playing Sheets

  package func showOnDeckEpisodeDetail() {
    Self.log.debug("Showing on-deck episode detail sheet")

    currentTab = .upNext
    presentOnDeckEpisodeDetail()
  }

  public func presentOnDeckEpisodeDetail() {
    guard let onDeck = Container.shared.sharedState().onDeck else {
      Self.log.debug("presentOnDeckEpisodeDetail: no on-deck episode, skipping sheet")
      return
    }

    Task {
      let podcastEpisode: PodcastEpisode?
      do {
        podcastEpisode = try await Container.shared.repo().podcastEpisode(onDeck.id)
      } catch {
        Self.log.caughtError("presentOnDeckEpisodeDetail: failed to fetch \(onDeck.id)", error)
        if ErrorKit.isRemarkable(error) { Container.shared.alert()(ErrorKit.message(for: error)) }
        return
      }

      guard let podcastEpisode else {
        Self.log.debug("presentOnDeckEpisodeDetail: episode \(onDeck.id) not found, skipping sheet")
        return
      }

      Container.shared.openEpisodeDetailSheet()(podcastEpisode)
    }
  }

  package func showPlayBarSheet() {
    Self.log.debug("Showing play bar sheet")

    currentTab = .upNext
    presentPlayBarSheet(viewModel: PlayBarViewModel())
  }

  public func presentPlayBarSheet(viewModel: PlayBarViewModel) {
    Self.log.debug("Presenting play bar sheet")

    Container.shared.openPlayBarSheet()(viewModel)
  }

  // MARK: - Episodes

  public let episodes = PathManager()

  // MARK: - Podcasts

  public let podcasts = PathManager()

  // MARK: - Podcast Navigation

  public func showPodcastList(_ viewType: PodcastsViewType) {
    Self.log.debug("Showing podcast list: \(viewType)")

    sheet.dismiss()
    podcasts.path = [.podcastsViewType(viewType)]
    currentTab = .podcasts
  }

  public func showPodcast(_ podcast: Podcast) {
    Self.log.debug("Showing podcast: \(podcast.toString)")

    sheet.dismiss()
    podcasts.path = [
      .podcastsViewType(podcast.subscribed ? .subscribed : .unsubscribed),
      .podcast(DisplayedPodcast(podcast)),
    ]
    currentTab = .podcasts
  }

  public func showEpisode(_ podcastEpisode: PodcastEpisode, startTime: Int? = nil) {
    Self.log.debug("Showing PodcastEpisode: \(podcastEpisode.toString)")

    sheet.dismiss()
    podcasts.path = [
      .podcastsViewType(podcastEpisode.podcast.subscribed ? .subscribed : .unsubscribed),
      .podcast(DisplayedPodcast(podcastEpisode.podcast)),
      .episode(DisplayedEpisode(podcastEpisode), startTime: startTime),
    ]
    currentTab = .podcasts
  }
}
