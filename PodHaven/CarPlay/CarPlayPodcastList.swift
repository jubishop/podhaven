// Copyright Justin Bishop, 2026

import CarPlay
import FactoryKit
import Foundation
import PodHavenData

@MainActor
final class CarPlayPodcastList {
  typealias Entry = PodcastWithEpisodeMetadata<ListablePodcast>
  @DynamicInjected(\.carPlayListLimits) private var limits
  let template: CPListTemplate
  private let rows: CarPlayListRows<Podcast.ID>
  private let select: (Podcast.ID) -> Void
  private var entries: [Entry] = []
  private var leading: [CPListItem] = []
  private var restricted = false
  private var header = ""

  init(
    template: CPListTemplate,
    artwork: CarPlayArtwork,
    select: @escaping (Podcast.ID) -> Void
  ) {
    self.template = template
    rows = CarPlayListRows(template: template, artwork: artwork, subject: "podcast")
    self.select = select
  }

  func update(_ entries: [Entry], header: String = "", leading: [CPListItem] = [], restricted: Bool)
  {
    for item in self.leading where !leading.contains(where: { $0 === item }) { item.handler = nil }
    self.entries = entries
    self.leading = leading
    self.header = header
    self.restricted = restricted
    render()
  }

  private func render() {
    let slice = rows.slice(
      count: entries.count,
      limits: limits(),
      restricted: restricted,
      leading: leading.count
    )
    let visible = Array(entries[slice.range])
    rows.keep(Set(visible.map { $0.podcast.id }))
    var items = Array(leading.prefix(slice.leadingCount))
    for entry in visible {
      let podcast = entry.podcast
      let row = rows.row(podcast.id, text: podcast.title)
      var detail =
        entry.episodeCount == 0 ? "No saved episodes" : "\(entry.episodeCount) saved episodes"
      if let date = entry.mostRecentEpisodeDate {
        detail += " · \(date.formatted(date: .abbreviated, time: .omitted))"
      }
      if slice.limited, podcast.id == visible.last?.podcast.id {
        detail += " · More podcasts available when vehicle limits permit."
      }
      row.setDetailText(detail)
      row.accessoryType = .disclosureIndicator
      row.handler = { [weak self, weak row] _, completion in
        completion()
        guard let self, let row, self.rows.shows(row, for: podcast.id) else { return }
        self.select(podcast.id)
      }
      rows.loadArtwork(podcast.image, for: podcast.id, into: row)
      items.append(row)
    }
    items += rows.pageControls(slice) { [weak self] in self?.render() }
    rows.showVehicleLimit(slice)
    template.updateSections(
      items.isEmpty ? [] : [CPListSection(items: items, header: header, sectionIndexTitle: nil)]
    )
  }

  func setArtworkEnabled(_ enabled: Bool) {
    if rows.setArtworkEnabled(enabled) { render() }
  }

  func stop() {
    rows.stop()
    for item in leading { item.handler = nil }
    leading = []
  }
}
