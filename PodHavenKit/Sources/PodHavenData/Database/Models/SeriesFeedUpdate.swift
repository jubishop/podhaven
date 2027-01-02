// Copyright Justin Bishop, 2027

// What a feed's update left for `RefreshManager` to do.
public struct SeriesFeedUpdate: Sendable {
  public let automation: NewEpisodeAutomation?
  // Whether it stored new publisher transcripts to import.
  public let publisherTranscriptWorkCreated: Bool
}
