// Copyright Justin Bishop, 2026

public import Foundation

// Persisted payload changes require a database migration that rewrites or
// clears stored JSON.
public struct TranscriptWord: Codable, Hashable, Sendable {
  public let start: TimeInterval
  public let end: TimeInterval
  public let text: String

  public init(start: TimeInterval, end: TimeInterval, text: String) {
    self.start = start
    self.end = end
    self.text = text
  }
}

public struct TranscriptSegment: Codable, Hashable, Sendable {
  public let start: TimeInterval
  public let end: TimeInterval
  public let text: String
  public let words: [TranscriptWord]

  public init(
    start: TimeInterval,
    end: TimeInterval,
    text: String,
    words: [TranscriptWord] = []
  ) {
    self.start = start
    self.end = end
    self.text = text
    self.words = words
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    start = try container.decode(TimeInterval.self, forKey: .start)
    end = try container.decode(TimeInterval.self, forKey: .end)
    text = try container.decode(String.self, forKey: .text)
    words = try container.decodeIfPresent([TranscriptWord].self, forKey: .words) ?? []
  }
}

public struct Transcript: Codable, Hashable, Sendable {
  public let segments: [TranscriptSegment]
  public let locale: String
  public let createdAt: Date

  public init(segments: [TranscriptSegment], locale: String, createdAt: Date) {
    self.segments = segments
    self.locale = locale
    self.createdAt = createdAt
  }

  public init(decoding json: String) throws {
    self = try JSONDecoder().decode(Self.self, from: Data(json.utf8))
  }

  public func jsonString() throws -> String {
    String(decoding: try JSONEncoder().encode(self), as: UTF8.self)
  }

  public func activeSegmentIndex(at currentTime: TimeInterval) -> Int? {
    guard currentTime.isFinite else { return nil }
    return segments.lastIndex { segment in
      segment.start <= currentTime && currentTime < segment.end
    }
  }
}

public struct TranscriptionCheckpoint: Codable, Hashable, Sendable {
  private static let timeTolerance: TimeInterval = 0.01

  public let segments: [TranscriptSegment]
  public let audioTime: TimeInterval
  public let duration: TimeInterval
  public let locale: String
  public let audioSHA256: String

  public var progress: Double {
    guard duration > 0 else { return 0 }
    return min(1, max(0, audioTime / duration))
  }

  public init(
    segments: [TranscriptSegment],
    audioTime: TimeInterval,
    duration: TimeInterval,
    locale: String,
    audioSHA256: String
  ) {
    self.segments = segments
    self.audioTime = audioTime
    self.duration = duration
    self.locale = locale
    self.audioSHA256 = audioSHA256
  }

  public init(decoding json: String) throws {
    self = try JSONDecoder().decode(Self.self, from: Data(json.utf8))
  }

  public func jsonString() throws -> String {
    String(decoding: try JSONEncoder().encode(self), as: UTF8.self)
  }

  public func isCompatible(
    duration: TimeInterval,
    locale: Locale,
    audioSHA256: String
  ) -> Bool {
    guard
      duration > 0
        && audioTime >= 0
        && audioTime <= duration
        && abs(self.duration - duration) <= Self.timeTolerance
        && self.locale == locale.identifier(.bcp47)
        && self.audioSHA256 == audioSHA256
    else {
      return false
    }
    return segments.allSatisfy { segment in
      guard segment.start >= 0 && segment.start <= audioTime + Self.timeTolerance else {
        return false
      }
      guard segment.end >= segment.start && segment.end <= audioTime + Self.timeTolerance else {
        return false
      }
      return segment.words.allSatisfy { word in
        word.start + Self.timeTolerance >= segment.start
          && word.end >= word.start
          && word.end <= segment.end + Self.timeTolerance
      }
    }
  }

  public func merging(
    _ newSegments: [TranscriptSegment],
    from startTime: TimeInterval,
    through endTime: TimeInterval
  ) -> Self {
    let retainedSegments = segments.filter { segment in
      segment.end <= startTime
    }
    let earliestReplacementStart = max(0, startTime - Self.timeTolerance)
    let replacementSegments = newSegments.filter {
      $0.start >= earliestReplacementStart
        && $0.start < endTime
        && $0.end > startTime
    }
    return Self(
      segments: retainedSegments + replacementSegments,
      audioTime: endTime,
      duration: duration,
      locale: locale,
      audioSHA256: audioSHA256
    )
  }
}
