// Copyright Justin Bishop, 2026

#if DEBUG
import Foundation
import GRDB
import PodHavenData

enum SampleLibrary {
  static let queue = ["Planting Bulbs", "Finding Orion", "Watering Wisely"]

  static func write(to url: URL) throws {
    let appDB = AppDB.onDisk(at: url)
    let now = Date()
    try appDB.unsafeTestDB.write { db in
      for sample in SamplePodcast.library {
        let podcast = try sample.unsavedPodcast(subscribedOn: now)
          .insertAndFetch(db, as: Podcast.self)
        for var episode in try sample.unsavedEpisodes(asOf: now) {
          episode.podcastId = podcast.id
          try episode.insert(db)
        }
      }
    }
    try appDB.unsafeTestDB.close()
  }
}
#endif
