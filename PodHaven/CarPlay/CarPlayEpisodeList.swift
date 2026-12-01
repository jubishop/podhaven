// Copyright Justin Bishop, 2026

import AVFoundation
import CarPlay
import FactoryKit
import Foundation
import SwiftUI

struct CarPlayEpisodeRow: Equatable {
  let id: Episode.ID
  let title: String
  let podcast: String
  let image: URL
  let duration: CMTime
  let currentTime: CMTime
  let downloaded: Bool
  let finished: Bool

  init(_ episode: ListablePodcastEpisode) {
    id = episode.id
    title = episode.title
    podcast = episode.podcastTitle
    image = episode.image
    duration = episode.duration
    currentTime = episode.currentTime
    downloaded = episode.cacheStatus == .cached
    finished = episode.finished
  }

  // Whole seconds, so sub-second playback ticks leave the row unchanged.
  init(_ episode: OnDeck) {
    id = episode.id
    title = episode.title
    podcast = episode.podcastTitle
    image = episode.image
    duration = episode.duration
    currentTime = .seconds(episode.currentTime.safe.seconds.rounded(.down))
    downloaded = episode.cacheStatus == .cached
    finished = episode.finished
  }

  func detail(remaining: Bool, current: Bool, listeningState: Bool = false) -> String {
    var parts = [podcast]
    if duration.seconds.isFinite, duration.seconds > 0 {
      let time =
        remaining ? CMTime.seconds(max(0, duration.seconds - currentTime.safe.seconds)) : duration
      parts.append(remaining ? "\(time.shortDescription) remaining" : time.shortDescription)
    }
    if current { parts.append("Current episode") }
    if listeningState {
      parts.append(
        finished ? "Finished" : (currentTime.safe.seconds > 0 ? "In progress" : "Not started")
      )
    }
    if downloaded { parts.append("Downloaded") }
    return parts.joined(separator: " · ")
  }
}

@MainActor
final class CarPlayEpisodeList {
  struct Section: Equatable {
    let title: String
    let episodes: [CarPlayEpisodeRow]
  }

  // Everything an update renders. Paging and artwork re-render directly.
  private struct Content: Equatable {
    let sections: [Section]
    let restricted: Bool
    let leading: [ObjectIdentifier]
    let emptyTitle: String
    let emptySubtitle: String
    let currentEpisodeID: Episode.ID?
    let playing: Bool
    let remaining: Bool
    let limits: CarPlayListLimits
  }

  @DynamicInjected(\.sharedState) private var sharedState
  @DynamicInjected(\.userSettings) private var userSettings
  @DynamicInjected(\.carPlayListLimits) private var limits
  let template: CPListTemplate
  private let selection: CarPlaySelection
  private let rows: CarPlayListRows<Episode.ID>
  private var sections: [Section] = []
  private var content: Content?
  private var restricted = false
  private var leadingItems: [CPListItem] = []
  private let listeningState: Bool
  private var emptyTitle = "Your queue is empty"
  private var emptySubtitle = "Add episodes to Up Next in PodHaven."

  init(
    template: CPListTemplate,
    selection: CarPlaySelection,
    artwork: CarPlayArtwork,
    listeningState: Bool = false
  ) {
    self.template = template
    self.selection = selection
    rows = CarPlayListRows(template: template, artwork: artwork, subject: "episode")
    self.listeningState = listeningState
    template.emptyViewTitleVariants = ["Your queue is empty"]
    template.emptyViewSubtitleVariants = ["Add episodes to Up Next in PodHaven."]
  }

  func update(
    _ sections: [Section],
    restricted: Bool,
    leading: [CPListItem] = [],
    emptyTitle: String = "Your queue is empty",
    emptySubtitle: String = "Add episodes to Up Next in PodHaven."
  ) {
    let content = Content(
      sections: sections,
      restricted: restricted,
      leading: leading.map(ObjectIdentifier.init),
      emptyTitle: emptyTitle,
      emptySubtitle: emptySubtitle,
      currentEpisodeID: sharedState.currentEpisodeID,
      playing: sharedState.playbackStatus.playing,
      remaining: userSettings.showTimeRemainingInEpisodeLists,
      limits: limits()
    )
    guard content != self.content else { return }
    self.content = content
    for item in leadingItems where !leading.contains(where: { $0 === item }) { item.handler = nil }
    leadingItems = leading
    self.emptyTitle = emptyTitle
    self.emptySubtitle = emptySubtitle
    self.sections = sections
    self.restricted = restricted
    render()
  }

  private func render() {
    let limits = limits()
    let all = sections.flatMap { section in section.episodes.map { (section.title, $0) } }
    let slice = rows.slice(
      count: all.count,
      limits: limits,
      restricted: restricted,
      leading: leadingItems.count
    )
    if !rows.showVehicleLimit(slice) {
      template.emptyViewTitleVariants = [emptyTitle]
      template.emptyViewSubtitleVariants = [emptySubtitle]
    }
    let visible = Array(all[slice.range])
    rows.keep(Set(visible.map { $0.1.id }))
    var groups: [(String, [CPListItem])] = []
    if slice.leadingCount > 0 {
      groups.append(("", Array(leadingItems.prefix(slice.leadingCount))))
    }
    for (title, episode) in visible {
      let item = rows.row(episode.id, text: episode.title)
      let current = sharedState.currentEpisodeID == episode.id
      var detail = episode.detail(
        remaining: userSettings.showTimeRemainingInEpisodeLists,
        current: current,
        listeningState: listeningState
      )
      if slice.limited, episode.id == visible.last?.1.id {
        detail += " · More episodes available when vehicle limits permit."
      }
      item.setDetailText(detail)
      item.isPlaying = current && sharedState.playbackStatus.playing
      item.playingIndicatorLocation = .trailing
      let duration = episode.duration.seconds
      let progress =
        duration.isFinite && duration > 0 ? episode.currentTime.safe.seconds / duration : 0
      item.playbackProgress = CGFloat(min(1, max(0, progress)))
      item.handler = { [weak selection] _, completion in
        guard let selection else {
          completion()
          return
        }
        selection.select(episode.id, completion: completion)
      }
      rows.loadArtwork(episode.image, for: episode.id, into: item)
      if groups.last?.0 == title {
        groups[groups.count - 1].1.append(item)
      } else {
        groups.append((title, [item]))
      }
    }
    let navigation = rows.pageControls(slice) { [weak self] in self?.render() }
    if slice.canPage { groups.append(("Pages", navigation)) }
    if groups.count > max(0, limits.sections) {
      let title = sections.count == 1 ? sections[0].title : ""
      groups = limits.sections > 0 ? [(title, groups.flatMap(\.1))] : []
    }
    template.updateSections(
      groups.map { CPListSection(items: $0.1, header: $0.0, sectionIndexTitle: nil) }
    )
  }

  func setArtworkEnabled(_ enabled: Bool) {
    if rows.setArtworkEnabled(enabled) { render() }
  }

  func resetPage() {
    rows.resetPage()
    content = nil
  }

  func stop() {
    rows.stop()
    for item in leadingItems { item.handler = nil }
    leadingItems = []
    content = nil
  }
}

#if DEBUG
private struct CarPlayEpisodePreview: View {
  let empty: Bool
  var body: some View {
    if empty {
      ContentUnavailableView(
        "Your queue is empty",
        systemImage: AppIcon.upNext.systemImageName,
        description: Text("Add episodes to Up Next in PodHaven.")
      )
    } else {
      List {
        Section("Current episode") {
          VStack(alignment: .leading) {
            Text("An episode in progress")
            Text("Example podcast · 24m remaining · Current episode · Downloaded").font(.caption)
            ProgressView(value: 0.4)
          }
        }
        Section("Up Next") {
          Text("Another episode")
          Text("Loading episode…")
        }
        Section("Recommended") { Text("A recommended episode") }
        Button("Next page") {}
        Text("Couldn't play this episode. Try again.")
      }
    }
  }
}
#Preview("CarPlay episode content") { CarPlayEpisodePreview(empty: false) }
#Preview("CarPlay empty queue") { CarPlayEpisodePreview(empty: true) }
#endif
