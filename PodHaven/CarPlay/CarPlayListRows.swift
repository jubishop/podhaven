// Copyright Justin Bishop, 2026

import CarPlay
import FactoryKit
import Foundation
import Logging
import Nuke
import PodHavenKit

// The row identity, artwork, paging, and vehicle-limit state that CarPlay's
// podcast and episode lists share.
@MainActor
final class CarPlayListRows<ID: Hashable & Sendable> {
  @DynamicInjected(\.imagePipeline) private var imagePipeline
  private static var log: Logger { Log.as(LogSubsystem.CarPlay.listRows) }
  private let template: CPListTemplate
  private let artwork: CarPlayArtwork
  private let subject: String
  private var rows: [ID: CPListItem] = [:]
  private var imageURLs: [ID: URL] = [:]
  private var artworkTasks: [ID: Task<Void, Never>] = [:]
  private var controls: [CPListItem] = []
  private var page = 0
  private var artworkEnabled = true

  // `subject` names what a row shows, such as "episode", in artwork failure logs.
  init(template: CPListTemplate, artwork: CarPlayArtwork, subject: String) {
    self.template = template
    self.artwork = artwork
    self.subject = subject
  }

  func slice(
    count: Int,
    limits: CarPlayListLimits,
    restricted: Bool,
    leading: Int
  ) -> CarPlayPage {
    let slice = CarPlayPage(
      count: count,
      page: page,
      limits: limits,
      restricted: restricted,
      leading: leading
    )
    page = slice.index
    return slice
  }

  // Returns whether the vehicle's limits left the page empty.
  @discardableResult
  func showVehicleLimit(_ slice: CarPlayPage) -> Bool {
    guard slice.limited, slice.range.isEmpty else { return false }
    template.emptyViewTitleVariants = ["List unavailable"]
    template.emptyViewSubtitleVariants = ["Content is limited by the vehicle."]
    return true
  }

  // Releases rows outside `visible`, with their handlers and artwork.
  func keep(_ visible: Set<ID>) {
    for (id, row) in rows where !visible.contains(id) {
      row.handler = nil
      artworkTasks.removeValue(forKey: id)?.cancel()
      imageURLs.removeValue(forKey: id)
    }
    rows = rows.filter { visible.contains($0.key) }
  }

  func row(_ id: ID, text: String) -> CPListItem {
    let row = rows[id] ?? CPListItem(text: text, detailText: nil)
    rows[id] = row
    row.userInfo = id
    row.setText(text)
    return row
  }

  func shows(_ row: CPListItem, for id: ID) -> Bool { rows[id] === row }

  func loadArtwork(_ url: URL, for id: ID, into row: CPListItem) {
    guard artworkEnabled, imageURLs[id] != url else { return }
    artworkTasks.removeValue(forKey: id)?.cancel()
    imageURLs[id] = url
    row.setImage(nil)
    artworkTasks[id] = Task { [weak self, weak row, imagePipeline, artwork, subject] in
      do {
        let image = try await imagePipeline.image(for: artwork.request(url))
        guard !Task.isCancelled, let self, let row, self.rows[id] === row, self.imageURLs[id] == url
        else { return }
        row.setImage(image)
      } catch {
        Self.log.caughtError("CarPlay \(subject) artwork unavailable: \(subject)=\(id)", error)
      }
    }
  }

  // Replaces the page controls; a tapped control turns the page, then calls
  // `render`.
  func pageControls(
    _ slice: CarPlayPage,
    render: @escaping @MainActor () -> Void
  ) -> [CPListItem] {
    for control in controls { control.handler = nil }
    controls = slice.controls.map { control in
      let row = CPListItem(
        text: control.title,
        detailText: "Page \(control.target + 1) of \(slice.last + 1)"
      )
      row.handler = { [weak self, weak row] _, completion in
        completion()
        guard let self, let row, self.controls.contains(where: { $0 === row }) else { return }
        self.page = control.target
        render()
      }
      return row
    }
    return controls
  }

  // Returns whether the list must render again to load artwork.
  func setArtworkEnabled(_ enabled: Bool) -> Bool {
    guard artworkEnabled != enabled else { return false }
    artworkEnabled = enabled
    if !enabled { cancelArtwork() }
    return enabled
  }

  private func cancelArtwork() {
    for task in artworkTasks.values { task.cancel() }
    artworkTasks = [:]
    imageURLs = [:]
  }

  func resetPage() { page = 0 }

  func stop() {
    cancelArtwork()
    for row in rows.values { row.handler = nil }
    for row in controls { row.handler = nil }
    rows = [:]
    controls = []
  }
}
