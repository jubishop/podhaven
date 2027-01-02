// Copyright Justin Bishop, 2026

public import FactoryKit
import Foundation
public import GRDB

extension Container {
  public var newEpisodeAutomationStore: Factory<NewEpisodeAutomationStore> {
    Factory(self) {
      let appDB = self.appDB()
      return NewEpisodeAutomationStore(reader: appDB.reader, writer: appDB.writer)
    }
    .scope(.cached)
  }
}

public struct NewEpisodeAutomationStore: Sendable {
  private let reader: AppDB.Reader
  private let writer: AppDB.Writer

  fileprivate init(reader: AppDB.Reader, writer: AppDB.Writer) {
    self.reader = reader
    self.writer = writer
  }

  public static func insert(
    _ episodes: [Episode],
    of podcast: Podcast,
    in db: Database
  ) throws -> NewEpisodeAutomation {
    var jobs: Set<NewEpisodeAutomationJob> = []
    for kind in NewEpisodeAutomationJob.Kind.allCases where kind.isRequested(by: podcast) {
      for episode in episodes {
        let job = NewEpisodeAutomationJob(episodeId: episode.id, kind: kind)
        try job.insert(db)
        jobs.insert(job)
      }
    }
    return NewEpisodeAutomation(podcast: podcast, episodes: episodes, jobs: jobs)
  }

  public func unfinished() async throws -> [NewEpisodeAutomation] {
    try await reader.read { db in
      let jobs = try NewEpisodeAutomationJob.fetchAll(db)
      guard !jobs.isEmpty else { return [] }

      let jobsByEpisode = Dictionary(grouping: jobs, by: \.episodeId)
      let episodes =
        try Episode
        .withIDs(Set(jobsByEpisode.keys))
        .order(Episode.Columns.pubDate.desc)
        .fetchAll(db)
      let episodesByPodcast = Dictionary(grouping: episodes, by: \.podcastID)
      return
        try Podcast
        .withIDs(Set(episodesByPodcast.keys))
        .fetchAll(db)
        .map { podcast in
          let episodes = episodesByPodcast[podcast.id, default: []]
          return NewEpisodeAutomation(
            podcast: podcast,
            episodes: episodes,
            jobs: Set(episodes.flatMap { jobsByEpisode[$0.id, default: []] })
          )
        }
    }
  }

  public func remove(_ kind: NewEpisodeAutomationJob.Kind, of episodeIDs: [Episode.ID]) async throws
  {
    guard !episodeIDs.isEmpty else { return }

    try await writer.write { db in
      try NewEpisodeAutomationJob
        .filter(NewEpisodeAutomationJob.Columns.kind == kind)
        .filter(episodeIDs.contains(NewEpisodeAutomationJob.Columns.episodeId))
        .deleteAll(db)
    }
  }
}
