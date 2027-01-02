// Copyright Justin Bishop, 2025

import FactoryKit
public import Foundation
import GRDB
import Logging
public import Observation
import PodHavenKit
import Tagged

@Observable @MainActor public class ManualFeedEntryViewModel {
  @ObservationIgnored @DynamicInjected(\.navigation) private var navigation
  @ObservationIgnored @DynamicInjected(\.repo) private var repo

  private static let log = Log.as(LogSubsystem.SearchView.manual)

  // MARK: - Configuration

  private static let previewDebounceDuration: Duration = .milliseconds(400)

  // MARK: - State

  public enum LoadingState {
    case idle
    case loading
    case error(String)
  }

  public struct PodcastPreview {
    public let image: URL
    public let title: String
    public let mostRecentPostDate: Date?
    public let episodeCount: Int
  }

  public enum PreviewState {
    case idle
    case loading
    case loaded(PodcastPreview)
    case error(String)
  }

  public var state: LoadingState = .idle
  public var previewState: PreviewState = .idle
  public var urlText: String = "" {
    didSet {
      if urlText != oldValue {
        schedulePreview()
      }
    }
  }

  @ObservationIgnored private lazy var debouncePreview = Debounce(
    duration: Self.previewDebounceDuration
  )

  public var canSubmit: Bool {
    !urlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isLoading
  }

  private var isLoading: Bool {
    if case .loading = state { return true }
    return false
  }

  // MARK: - Initialization

  public init() {}

  // MARK: - Actions

  private func schedulePreview() {
    let trimmedURL = urlText.trimmingCharacters(in: .whitespacesAndNewlines)

    guard !trimmedURL.isEmpty, let url = URL(string: trimmedURL) else {
      debouncePreview.cancel()
      previewState = .idle
      return
    }

    let feedURL: FeedURL
    do {
      feedURL = try FeedURL(url).convertToHTTPSURL()
    } catch {
      debouncePreview.cancel()
      previewState = .idle
      return
    }

    debouncePreview { [weak self] in
      guard let self else { return }
      await fetchPreview(for: feedURL)
    }
  }

  private func fetchPreview(for feedURL: FeedURL) async {
    previewState = .loading

    do {
      let feed = try await PodcastFeed.parse(feedURL)
      try Task.checkCancellation()

      let unsavedPodcast = try feed.toUnsavedPodcast()
      let unsavedEpisodeArray = feed.toUnsavedEpisodes()

      let preview = PodcastPreview(
        image: unsavedPodcast.image,
        title: unsavedPodcast.title,
        mostRecentPostDate: unsavedEpisodeArray.first?.pubDate,
        episodeCount: unsavedEpisodeArray.count
      )

      previewState = .loaded(preview)
    } catch {
      Self.log.caughtError("fetchPreview: failed for \(feedURL)", error, level: .notice)
      guard !Task.isCancelled else { return }
      previewState = .error("Failed to load preview")
    }
  }

  @discardableResult
  public func submitURL() async -> Bool {
    let trimmedURL = urlText.trimmingCharacters(in: .whitespacesAndNewlines)

    guard !trimmedURL.isEmpty else {
      state = .error("Please enter a feed URL")
      return false
    }

    guard let url = URL(string: trimmedURL) else {
      state = .error("Please enter a valid URL")
      return false
    }

    let feedURL: FeedURL
    do {
      feedURL = try FeedURL(url).convertToHTTPSURL()
    } catch {
      Self.log.caughtError("submitURL: invalid URL '\(trimmedURL)'", error)
      state = .error("Please enter a valid URL")
      return false
    }

    state = .loading
    do {
      let podcastID = try await Podcast.getOrCreate(feedURL).id
      try await repo.markSubscribed(podcastID)
      guard let podcast = try await repo.podcast(podcastID)
      else { throw DatabaseError(message: "Podcast not found for ID \(podcastID)") }
      navigation.showPodcast(podcast)
      state = .idle
      urlText = ""
      return true
    } catch {
      Self.log.caughtError("submitURL: failed for \(url)", error, level: .notice)
      state = .error(ErrorKit.message(for: error))
      return false
    }
  }
}
