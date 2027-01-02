// Copyright Justin Bishop, 2026

import FactoryKit
import Foundation
import IdentifiedCollections
import PodHavenData
import PodHavenKitTesting
import Testing

@testable import PodHaven

@Suite("of tag delete confirmation tests", .container)
@MainActor final class TagDeleteConfirmationTests {
  @DynamicInjected(\.observatory) private var observatory
  @DynamicInjected(\.repo) private var repo

  @Test("deleteTag asks first before counts load, keeps a tag on Cancel, deletes one on Delete")
  func deleteTagConfirmsBeforeDeletingEvenWhenCountsHaveNotLoaded() async throws {
    let series = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: try Create.unsavedPodcast(),
        unsavedEpisodes: [try Create.unsavedEpisode()]
      )
    )
    let kept = try await repo.insertTag(UnsavedTag(name: "Listen Later"))
    let deleted = try await repo.insertTag(UnsavedTag(name: "Favorites"))
    try await repo.addTag(kept.id, to: series.episodes[0].id)
    try await repo.addTag(deleted.id, to: series.episodes[0].id)
    let viewModel = TagsSettingsViewModel()

    viewModel.deleteTag(kept.id)
    let cancelled = try await answerAlert("Cancel")

    #expect(cancelled.title == "Delete Tag?")
    #expect(try await observatory.tags().get()[id: kept.id] != nil)

    viewModel.deleteTag(deleted.id)
    try await answerAlert("Delete")

    try await Wait.until(
      { @MainActor in try await self.observatory.tags().get()[id: deleted.id] == nil },
      { "Expected Delete to remove tag \(deleted.id)" }
    )
    #expect(try await observatory.tags().get()[id: kept.id] != nil)
  }

  @Test("deleteTag asks first, keeps a tag on Cancel, and deletes one on Delete")
  func deleteTagConfirmsBeforeDeleting() async throws {
    let kept = try await repo.insertTag(UnsavedTag(name: "News"))
    let deleted = try await repo.insertTag(UnsavedTag(name: "Tech"))
    let keptViewModel = TagEditorViewModel(
      mode: .edit(kept.id),
      name: kept.name,
      icon: kept.icon,
      podcastCount: 2,
      episodeCount: 1
    )
    let deletedViewModel = TagEditorViewModel(
      mode: .edit(deleted.id),
      name: deleted.name,
      icon: deleted.icon,
      podcastCount: 0,
      episodeCount: 0
    )

    keptViewModel.deleteTag()
    let cancelled = try await answerAlert("Cancel")

    #expect(cancelled.title == "Delete Tag?")
    #expect(
      cancelled.message
        == "\"News\" is used by 2 podcasts and 1 episode. Are you sure you want to delete it?"
    )
    #expect(try await observatory.tags().get()[id: kept.id] != nil)

    deletedViewModel.deleteTag()
    let confirmed = try await answerAlert("Delete")

    #expect(confirmed.message == "Are you sure you want to delete \"Tech\"?")
    try await Wait.until(
      { @MainActor in try await self.observatory.tags().get()[id: deleted.id] == nil },
      { "Expected Delete to remove tag \(deleted.id)" }
    )
    #expect(try await observatory.tags().get()[id: kept.id] != nil)
  }
}
