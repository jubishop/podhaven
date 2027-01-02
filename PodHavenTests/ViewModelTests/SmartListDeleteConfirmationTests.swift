// Copyright Justin Bishop, 2027

import FactoryKit
import PodHavenData
import PodHavenKitTesting
import Testing

@testable import PodHaven

@Suite("of Smart List delete confirmation tests", .container)
@MainActor final class SmartListDeleteConfirmationTests {
  @DynamicInjected(\.smartListRepo) private var smartListRepo

  @Test("deleteSmartList asks first, keeps a list on Cancel, and deletes one on Delete")
  func deleteConfirmsBeforeDeleting() async throws {
    let lists = try await smartListRepo.fetchAll()
    try #require(lists.count >= 2)
    let kept = lists[0]
    let deleted = lists[1]
    let viewModel = EpisodesViewModel()

    viewModel.deleteSmartList(kept)
    let cancelled = try await answerAlert("Cancel")

    #expect(cancelled.title == "Delete Smart List?")
    #expect(cancelled.message == "Are you sure you want to delete \"\(kept.title)\"?")
    #expect(try await smartListRepo.fetchAll().count == lists.count)

    viewModel.deleteSmartList(deleted)
    let confirmed = try await answerAlert("Delete")

    #expect(confirmed.message == "Are you sure you want to delete \"\(deleted.title)\"?")
    try await Wait.until(
      { @MainActor in try await self.smartListRepo.fetchOne(deleted.id) == nil },
      { "Expected Delete to remove smart list \(deleted.id)" }
    )
    #expect(try await smartListRepo.fetchOne(kept.id) != nil)
    #expect(try await smartListRepo.fetchAll().count == lists.count - 1)
    withExtendedLifetime(viewModel) {}
  }

  @Test("requestDelete asks first, keeps a list on Cancel, and deletes one on Delete")
  func requestDeleteConfirmsBeforeDeleting() async throws {
    let lists = try await smartListRepo.fetchAll()
    try #require(lists.count >= 2)
    let kept = lists[0]
    let deleted = lists[1]
    let keptViewModel = SmartListEditorViewModel(
      mode: .edit(kept.id),
      title: kept.title,
      filter: kept.filter
    )
    let deletedViewModel = SmartListEditorViewModel(
      mode: .edit(deleted.id),
      title: deleted.title,
      filter: deleted.filter
    )

    keptViewModel.requestDelete()
    let cancelled = try await answerAlert("Cancel")

    #expect(cancelled.title == "Delete Smart List?")
    #expect(cancelled.message == "Are you sure you want to delete \"\(kept.title)\"?")
    #expect(try await smartListRepo.fetchOne(kept.id) != nil)

    deletedViewModel.requestDelete()
    let confirmed = try await answerAlert("Delete")

    #expect(confirmed.message == "Are you sure you want to delete \"\(deleted.title)\"?")
    try await Wait.until(
      { @MainActor in try await self.smartListRepo.fetchOne(deleted.id) == nil },
      { "Expected Delete to remove smart list \(deleted.id)" }
    )
    #expect(try await smartListRepo.fetchOne(kept.id) != nil)
  }
}
