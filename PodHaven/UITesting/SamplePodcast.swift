// Copyright Justin Bishop, 2026

#if DEBUG
import CoreMedia
import Foundation
import PodHavenData
import PodHavenKit
import Tagged
import UIKit

// A made-up podcast, which the sample library, its feed, and a search all describe alike.
struct SamplePodcast {
  struct Episode {
    let title: String
    let daysOld: Int
    // Its own artwork, in place of the podcast's.
    var artwork: UIColor?
    var transcript: [String] = []
  }

  let iTunesID: Int
  let slug: String
  let title: String
  let description: String
  // The one color of its artwork. The queue's episodes have black, green, and white artwork in turn, for
  // what the player shows over it. In dark mode, green leaves its glass brightest, and white its
  // transcript panel. In light mode, black leaves both darkest.
  let artwork: UIColor
  let episodes: [Episode]

  static let library = [
    SamplePodcast(
      iTunesID: 1,
      slug: "garden-hour",
      title: "Garden Hour",
      description: "An hour outdoors every week.",
      artwork: .black,
      episodes: [
        Episode(
          title: "Planting Bulbs",
          daysOld: 1,
          transcript: ["Dig twice as deep as the bulb.", "Then point it up."]
        ),
        Episode(
          title: "Watering Wisely",
          daysOld: 8,
          artwork: .white,
          transcript: ["Water the roots, not the leaves.", "Then let the soil dry."]
        ),
        Episode(title: "Pruning Roses", daysOld: 15),
      ]
    ),
    SamplePodcast(
      iTunesID: 2,
      slug: "night-sky",
      title: "Night Sky",
      description: "What to look for after dark.",
      artwork: .green,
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
    artwork: UIColor(red: 0.7, green: 0.28, blue: 0.28, alpha: 1),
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

  func mediaURL(for episode: Episode) -> URL { url(slug(of: episode) + ".wav") }

  func imageURL(for episode: Episode) -> URL? {
    episode.artwork == nil ? nil : url(slug(of: episode) + ".png")
  }

  private func slug(of episode: Episode) -> String {
    episode.title.lowercased().replacing(" ", with: "-")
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
        image: imageURL(for: episode),
        queueOrder: SampleLibrary.queue.firstIndex(of: episode.title),
        queueDate: SampleLibrary.queue.contains(episode.title) ? date : nil,
        transcript: transcript(of: episode, asOf: date)?.jsonString()
      )
    }
  }

  // Each text lasts as long as the others, so the first is the one being played.
  private func transcript(of episode: Episode, asOf date: Date) -> Transcript? {
    guard !episode.transcript.isEmpty else { return nil }
    let length = SampleAudio.duration.seconds / Double(episode.transcript.count)
    return Transcript(
      segments: episode.transcript.enumerated()
        .map { index, text in
          TranscriptSegment(
            start: length * Double(index),
            end: length * Double(index + 1),
            text: text
          )
        },
      locale: "en-US",
      createdAt: date
    )
  }
}

extension SamplePodcast.Episode {
  func pubDate(asOf date: Date) -> Date {
    date.addingTimeInterval(-.days(Double(daysOld)))
  }
}
#endif
