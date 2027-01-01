// Copyright Justin Bishop, 2026

#if DEBUG
import CoreMedia
import Foundation
import PodHavenKit
import Tagged

// A made-up podcast, which the sample library, its feed, and a search all describe alike.
struct SamplePodcast {
  struct Episode {
    let title: String
    let daysOld: Int
  }

  let iTunesID: Int
  let slug: String
  let title: String
  let description: String
  let episodes: [Episode]

  static let library = [
    SamplePodcast(
      iTunesID: 1,
      slug: "garden-hour",
      title: "Garden Hour",
      description: "An hour outdoors every week.",
      episodes: [
        Episode(title: "Planting Bulbs", daysOld: 1),
        Episode(title: "Watering Wisely", daysOld: 8),
        Episode(title: "Pruning Roses", daysOld: 15),
      ]
    ),
    SamplePodcast(
      iTunesID: 2,
      slug: "night-sky",
      title: "Night Sky",
      description: "What to look for after dark.",
      episodes: [
        Episode(title: "Finding Orion", daysOld: 2),
        Episode(title: "Counting Meteors", daysOld: 9),
        Episode(title: "Mapping the Moon", daysOld: 16),
      ]
    ),
  ]

  // Only a search finds it.
  static let undiscovered = SamplePodcast(
    iTunesID: 3,
    slug: "kitchen-table",
    title: "Kitchen Table",
    description: "Cooking for people in no hurry.",
    episodes: [
      Episode(title: "Baking Bread", daysOld: 3),
      Episode(title: "Sharpening Knives", daysOld: 10),
    ]
  )

  static let all = library + [undiscovered]

  // MARK: - Addresses

  // The .test domain never resolves.
  static let host = "sample.podhaven.test"

  var feedURL: URL { url("feed.xml") }
  var imageURL: URL { url("image.png") }

  func mediaURL(for episode: Episode) -> URL {
    url(episode.title.lowercased().replacing(" ", with: "-") + ".wav")
  }

  private func url(_ file: String) -> URL {
    guard let url = URL(string: "https://\(Self.host)/\(slug)/\(file)") else {
      Assert.fatal("Invalid sample file: \(slug)/\(file)")
    }
    return url
  }

  func description(of episode: Episode) -> String {
    "\(title) on \(episode.title.lowercased())."
  }

  // MARK: - Library

  func unsavedPodcast(subscribedOn date: Date) throws -> UnsavedPodcast {
    try UnsavedPodcast(
      feedURL: FeedURL(feedURL),
      iTunesID: ITunesPodcastID(iTunesID),
      title: title,
      image: imageURL,
      description: description,
      link: nil,
      lastUpdate: date,
      subscriptionDate: date
    )
  }

  func unsavedEpisodes(asOf date: Date) throws -> [UnsavedEpisode] {
    try episodes.map { episode in
      try UnsavedEpisode(
        guid: GUID(mediaURL(for: episode).absoluteString),
        mediaURL: MediaURL(mediaURL(for: episode)),
        title: episode.title,
        pubDate: episode.pubDate(asOf: date),
        duration: SampleAudio.duration,
        description: description(of: episode),
        link: nil,
        image: nil,
        queueOrder: SampleLibrary.queue.firstIndex(of: episode.title),
        queueDate: SampleLibrary.queue.contains(episode.title) ? date : nil
      )
    }
  }
}

extension SamplePodcast.Episode {
  func pubDate(asOf date: Date) -> Date {
    date.addingTimeInterval(-.days(Double(daysOld)))
  }
}
#endif
