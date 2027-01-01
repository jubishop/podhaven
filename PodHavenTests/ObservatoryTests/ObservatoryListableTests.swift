// Copyright Justin Bishop, 2026

import FactoryKit
import Foundation
import GRDB
import IdentifiedCollections
import PodHavenData
import PodHavenKitTesting
import Tagged
import Testing

@testable import PodHaven

@Suite("of Observatory listable tracked-region tests", .container)
actor ObservatoryListableTests {
  @DynamicInjected(\.appDB) private var appDB
  @DynamicInjected(\.observatory) private var observatory
  @DynamicInjected(\.repo) private var repo

  // MARK: - ListablePodcastEpisode

  @Test("ListablePodcastEpisode.request tracks only the columns it reads")
  func testListablePodcastEpisodeTrackedRegion() async throws {
    let series = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: try Create.unsavedPodcast(),
        unsavedEpisodes: [try Create.unsavedEpisode()]
      )
    )
    let episodeID = series.episodes[0].id
    let db = repo.db

    let region = try await db.read { db in
      try ListablePodcastEpisode.request(
        filter: Episode.Columns.id == episodeID
      )
      .databaseRegion(db)
    }

    // Episode columns ListablePodcastEpisode does NOT read must not trigger
    // (podcastId is tracked because GRDB needs it for the podcast JOIN)
    for column in ["description", "link"] {
      #expect(
        !region.isModified(
          byEventsOfKind: .update(tableName: "episode", columnNames: [column])
        ),
        "Region should not track episode column: \(column)"
      )
    }

    // Podcast columns ListablePodcastEpisode does NOT read must not trigger
    for column in [
      "description", "subscriptionDate", "lastUpdate", "notifyNewEpisodes",
      "queueAllEpisodes", "cacheAllEpisodes", "iTunesID", "link",
      "defaultPlaybackRate", "creationDate",
    ] {
      #expect(
        !region.isModified(
          byEventsOfKind: .update(tableName: "podcast", columnNames: [column])
        ),
        "Region should not track podcast column: \(column)"
      )
    }

    // Episode columns ListablePodcastEpisode DOES read must trigger
    for column in [
      "id", "guid", "mediaURL", "title", "pubDate", "duration",
      "image", "finishDate", "currentTime", "queueOrder", "saveInCache",
      "cachedFilename", "downloading", "podcastId", "creationDate",
      "queueDate",
    ] {
      #expect(
        region.isModified(
          byEventsOfKind: .update(tableName: "episode", columnNames: [column])
        ),
        "Region should track episode column: \(column)"
      )
    }

    // Podcast columns ListablePodcastEpisode DOES read must trigger
    // (id is tracked because GRDB needs it for the JOIN)
    for column in ["feedURL", "image", "title", "id"] {
      #expect(
        region.isModified(
          byEventsOfKind: .update(tableName: "podcast", columnNames: [column])
        ),
        "Region should track podcast column: \(column)"
      )
    }
  }

  @Test("listable podcastEpisodes() does not trigger on description-only changes")
  func testListablePodcastEpisodeDescriptionDeduplication() async throws {
    let series = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: try Create.unsavedPodcast(),
        unsavedEpisodes: [try Create.unsavedEpisode()]
      )
    )
    let episodeID = series.episodes[0].id

    let updateCount = Counter()

    let task = Task {
      do {
        let observation: SettledPlaybackObservation<[ListablePodcastEpisode]> =
          observatory.listablePodcastEpisodes(
            filter: Episode.Columns.id == episodeID
          )
        for try await _ in observation {
          await updateCount.increment()
        }
      } catch {
        Issue.record(error)
      }
    }
    defer { task.cancel() }

    // Wait for initial emission
    try await updateCount.wait(for: 1)

    // Description changes should NOT cause new emissions
    try await appDB.unsafeTestDB.write { db in
      try db.execute(
        sql: "UPDATE episode SET description = ? WHERE id = ?",
        arguments: ["Updated description", episodeID.rawValue]
      )
    }

    // Counter should still be at 1
    try await Wait.until(
      maxAttempts: 50,
      { await updateCount.maxValue == 1 },
      { "Expected maxValue to remain 1, got \(await updateCount.maxValue)" }
    )
  }

  @Test("listable podcastEpisodes() triggers on relevant column changes")
  func testListablePodcastEpisodeRelevantChanges() async throws {
    let series = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: try Create.unsavedPodcast(),
        unsavedEpisodes: [try Create.unsavedEpisode()]
      )
    )
    let episodeID = series.episodes[0].id

    let updateCount = Counter()

    let task = Task {
      do {
        let observation: SettledPlaybackObservation<[ListablePodcastEpisode]> =
          observatory.listablePodcastEpisodes(
            filter: Episode.Columns.id == episodeID
          )
        for try await _ in observation {
          await updateCount.increment()
        }
      } catch {
        Issue.record(error)
      }
    }
    defer { task.cancel() }

    // Wait for initial emission
    try await updateCount.wait(for: 1)

    // finishDate IS a tracked column
    _ = try await repo.markFinished(episodeID)
    try await updateCount.wait(for: 2)
  }

  // MARK: - ListablePodcast

  @Test(
    """
    PodcastWithEpisodeMetadata<ListablePodcast> tracks only the podcast columns \
    ListablePodcast reads
    """
  )
  func testListablePodcastTrackedRegion() async throws {
    try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: try Create.unsavedPodcast(),
        unsavedEpisodes: [try Create.unsavedEpisode()]
      )
    )
    let db = repo.db

    let region = try await db.read { db in
      try PodcastWithEpisodeMetadata<ListablePodcast>
        .all()
        .databaseRegion(db)
    }

    // Podcast columns ListablePodcast does NOT read must not trigger
    for column in [
      "description", "link", "lastUpdate", "defaultPlaybackRate",
      "queueAllEpisodes", "cacheAllEpisodes", "notifyNewEpisodes",
    ] {
      #expect(
        !region.isModified(
          byEventsOfKind: .update(tableName: "podcast", columnNames: [column])
        ),
        "Region should not track podcast column: \(column)"
      )
    }

    // Podcast columns ListablePodcast DOES read must trigger
    for column in [
      "id", "creationDate", "feedURL", "iTunesID", "image", "title",
      "subscriptionDate",
    ] {
      #expect(
        region.isModified(
          byEventsOfKind: .update(tableName: "podcast", columnNames: [column])
        ),
        "Region should track podcast column: \(column)"
      )
    }
  }

  @Test("listable podcastsWithEpisodeMetadata() does not trigger on description-only changes")
  func testListablePodcastDescriptionDeduplication() async throws {
    let series = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: try Create.unsavedPodcast(),
        unsavedEpisodes: [try Create.unsavedEpisode()]
      )
    )

    let updateCount = Counter()

    let task = Task {
      do {
        let observation: AsyncValueObservation<[PodcastWithEpisodeMetadata<ListablePodcast>]> =
          observatory.listablePodcastsWithEpisodeMetadata()
        for try await _ in observation {
          await updateCount.increment()
        }
      } catch {
        Issue.record(error)
      }
    }
    defer { task.cancel() }

    // Wait for initial emission
    try await updateCount.wait(for: 1)

    // Description changes should NOT cause new emissions
    try await appDB.unsafeTestDB.write { db in
      try db.execute(
        sql: "UPDATE podcast SET description = ? WHERE id = ?",
        arguments: ["Updated description", series.podcast.id.rawValue]
      )
    }

    // Counter should still be at 1
    try await Wait.until(
      maxAttempts: 50,
      { await updateCount.maxValue == 1 },
      { "Expected maxValue to remain 1, got \(await updateCount.maxValue)" }
    )
  }

  @Test("listable podcastsWithEpisodeMetadata() triggers on relevant column changes")
  func testListablePodcastRelevantChanges() async throws {
    let series = try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: try Create.unsavedPodcast(),
        unsavedEpisodes: [try Create.unsavedEpisode()]
      )
    )

    let updateCount = Counter()

    let task = Task {
      do {
        let observation: AsyncValueObservation<[PodcastWithEpisodeMetadata<ListablePodcast>]> =
          observatory.listablePodcastsWithEpisodeMetadata()
        for try await _ in observation {
          await updateCount.increment()
        }
      } catch {
        Issue.record(error)
      }
    }
    defer { task.cancel() }

    // Wait for initial emission
    try await updateCount.wait(for: 1)

    // title IS a tracked column
    try await appDB.unsafeTestDB.write { db in
      try db.execute(
        sql: "UPDATE podcast SET title = ? WHERE id = ?",
        arguments: ["New Title", series.podcast.id.rawValue]
      )
    }
    try await updateCount.wait(for: 2)
  }

  @Test(
    "listable podcastsWithEpisodeMetadata(feedURLs:iTunesIDs:) matches by feed URL or iTunes ID"
  )
  func testListablePodcastsByFeedURLsAndITunesIDs() async throws {
    let feedURL = FeedURL(URL.valid("https://by-feed.com/feed.rss"))
    let iTunesID = ITunesPodcastID(424242)

    try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: try Create.unsavedPodcast(feedURL: feedURL, title: "By Feed"),
        unsavedEpisodes: [try Create.unsavedEpisode()]
      )
    )
    try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: try Create.unsavedPodcast(iTunesID: iTunesID, title: "By iTunes"),
        unsavedEpisodes: [try Create.unsavedEpisode()]
      )
    )
    try await repo.insertSeries(
      UnsavedPodcastSeries(
        unsavedPodcast: try Create.unsavedPodcast(title: "Unrelated"),
        unsavedEpisodes: [try Create.unsavedEpisode()]
      )
    )

    let result: [PodcastWithEpisodeMetadata<ListablePodcast>] =
      try await observatory.listablePodcastsWithEpisodeMetadata([feedURL], iTunesIDs: [iTunesID])
      .get()

    let titles = Set(result.map(\.podcast.title))
    #expect(titles == Set(["By Feed", "By iTunes"]))
  }
}
