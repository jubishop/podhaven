// Copyright Justin Bishop, 2026

import Foundation

// An episode's stored transcript and where it came from. A stored transcript
// that won't decode is a value too, so its observation keeps going and a later
// valid transcript replaces it.
public struct EpisodeTranscript: Equatable, Sendable {
  public enum Content: Equatable, Sendable {
    case decoded(Transcript)
    case undecodable
  }

  public let content: Content
  public let publisherSource: PublisherTranscriptReference?

  public var decoded: Transcript? {
    guard case .decoded(let transcript) = content else { return nil }
    return transcript
  }

  public init(content: Content, publisherSource: PublisherTranscriptReference?) {
    self.content = content
    self.publisherSource = publisherSource
  }

  public init?(_ episode: UnsavedEpisode) {
    guard episode.hasTranscript else { return nil }
    if let transcript = episode.decodedTranscript {
      content = .decoded(transcript)
    } else {
      content = .undecodable
    }
    publisherSource = episode.publisherTranscriptSource
  }
}
