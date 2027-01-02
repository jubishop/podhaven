// Copyright Justin Bishop, 2026

import FactoryKit
import Foundation
import Logging
import PodHavenData
import PodHavenKit
import Tagged

extension Container {
  var widgetService: Factory<WidgetService> {
    Factory(self) { WidgetService() }.scope(.cached)
  }
}

struct WidgetService {
  @DynamicInjected(\.repo) private var repo

  private var navigation: Navigation { get async { await Container.shared.navigation() } }

  private static let log = Log.as(LogSubsystem.Widget.service)

  fileprivate init() {}

  // MARK: - URL Analysis

  static func isWidgetURL(_ url: URL) -> Bool {
    url.host == WidgetDeepLink.host
  }

  // MARK: - URL Handling

  func handleIncomingURL(_ url: URL) async {
    guard let deepLink = WidgetDeepLink(url: url) else {
      Self.log.warning("Unknown widget deep link path: \(url)")
      return
    }

    let navigation = await self.navigation
    switch deepLink {
    case .nowPlaying:
      Self.log.debug("Widget deep link: now-playing play bar sheet")
      await navigation.showPlayBarSheet()

    case .nowPlayingEpisode:
      Self.log.debug("Widget deep link: now-playing episode detail")
      await navigation.showOnDeckEpisodeDetail()

    case .queue:
      await navigation.showUpNext()

    case .queueEpisode(let episodeIDInt):
      let episodeID = Episode.ID(rawValue: episodeIDInt)
      Self.log.debug("Widget deep link: queue episode \(episodeID)")

      do {
        if let podcastEpisode = try await repo.podcastEpisode(episodeID) {
          await navigation.showEpisode(podcastEpisode)
        } else {
          Self.log.warning("Widget deep link: episode \(episodeID) not found")
          await navigation.showUpNext()
        }
      } catch {
        Self.log.caughtError(
          "Widget deep link: failed to fetch episode \(episodeID)",
          error
        )
        await navigation.showUpNext()
      }
    }
  }
}
