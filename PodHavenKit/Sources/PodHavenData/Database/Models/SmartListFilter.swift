// Copyright Justin Bishop, 2026

import Foundation
public import GRDB
import Logging
import PodHavenKit

// Flat, non-recursive filter value: a top group of conditions plus any number
// of nested groups, each holding only conditions (no deeper recursion). Each
// Condition/TagCondition writes an explicit `kind` discriminator in its Codable
// so new kinds can't break previously-saved JSON.
public struct SmartListFilter: Codable, DatabaseValueConvertible, Hashable, Sendable {
  private static let log = Log.as(LogSubsystem.Database.smartListFilter)

  public var combinator: Combinator
  public var conditions: [Condition]
  public var groups: [Group]

  public init(combinator: Combinator = .all, conditions: [Condition] = [], groups: [Group] = []) {
    self.combinator = combinator
    self.conditions = conditions
    self.groups = groups
  }

  public struct Group: Codable, Hashable, Sendable {
    public var combinator: Combinator
    public var conditions: [Condition]

    public init(combinator: Combinator = .all, conditions: [Condition] = []) {
      self.combinator = combinator
      self.conditions = conditions
    }
  }

  public enum Combinator: String, Codable, Sendable {
    case all
    case any
  }

  public enum TextField: String, Codable, Sendable {
    case title
    case description
    case titleOrDescription
  }

  public enum TextOp: String, Codable, Sendable, CaseIterable {
    case contains
    case doesNotContain
  }

  public enum PublishDateOp: String, Codable, Sendable, CaseIterable {
    case withinLast
    case olderThan
  }

  public enum StateCondition: String, Codable, Sendable, CaseIterable {
    case isQueued
    case isUnqueued
    case isFinished
    case isUnfinished
    case isStarted
    case isUnstarted
    case isCached
    case isUncached
    case isSaved
    case isLoved
    case isLiked
    case isDisliked
    case isNotInterested
    case isRated
    case isUnrated
    case wasPreviouslyQueued
    case isTranscribed
    case isNotTranscribed
  }

  // Nested under the Condition's `tag` key so its own `kind` doesn't collide
  // with the Condition discriminator.
  public enum TagCondition: Codable, Hashable, Sendable {
    case hasTag(Tag.ID)
    case doesNotHaveTag(Tag.ID)
    case hasAnyTag
    case hasNoTags

    private enum CodingKeys: String, CodingKey {
      case kind
      case tagID
    }
    private enum Kind: String {
      case hasTag
      case doesNotHaveTag
      case hasAnyTag
      case hasNoTags
    }

    public init(from decoder: any Decoder) throws {
      let container = try decoder.container(keyedBy: CodingKeys.self)
      let kind = try container.decode(String.self, forKey: .kind)
      switch kind {
      case Kind.hasTag.rawValue:
        self = .hasTag(try container.decode(Tag.ID.self, forKey: .tagID))
      case Kind.doesNotHaveTag.rawValue:
        self = .doesNotHaveTag(try container.decode(Tag.ID.self, forKey: .tagID))
      case Kind.hasAnyTag.rawValue:
        self = .hasAnyTag
      case Kind.hasNoTags.rawValue:
        self = .hasNoTags
      default:
        throw DecodingError.dataCorruptedError(
          forKey: .kind,
          in: container,
          debugDescription: "Unknown SmartListFilter.TagCondition kind '\(kind)'"
        )
      }
    }

    public func encode(to encoder: any Encoder) throws {
      var container = encoder.container(keyedBy: CodingKeys.self)
      switch self {
      case .hasTag(let id):
        try container.encode(Kind.hasTag.rawValue, forKey: .kind)
        try container.encode(id, forKey: .tagID)
      case .doesNotHaveTag(let id):
        try container.encode(Kind.doesNotHaveTag.rawValue, forKey: .kind)
        try container.encode(id, forKey: .tagID)
      case .hasAnyTag:
        try container.encode(Kind.hasAnyTag.rawValue, forKey: .kind)
      case .hasNoTags:
        try container.encode(Kind.hasNoTags.rawValue, forKey: .kind)
      }
    }
  }

  public enum Condition: Codable, Hashable, Sendable {
    case episodeText(TextField, TextOp, String)
    case episodeTranscript(TextOp, String)
    case podcastText(TextField, TextOp, String)
    case state(StateCondition)
    case tag(TagCondition)
    case duration(minSeconds: Int?, maxSeconds: Int?)
    case publishDate(PublishDateOp, days: Int)

    private enum CodingKeys: String, CodingKey {
      case kind
      case field
      case op
      case value
      case tag
      case minSeconds
      case maxSeconds
      case days
    }
    private enum Kind: String {
      case episodeText
      case episodeTranscript
      case podcastText
      case state
      case tag
      case duration
      case publishDate
    }

    public init(from decoder: any Decoder) throws {
      let container = try decoder.container(keyedBy: CodingKeys.self)
      let kind = try container.decode(String.self, forKey: .kind)
      switch kind {
      case Kind.episodeText.rawValue:
        self = .episodeText(
          try container.decode(TextField.self, forKey: .field),
          try container.decode(TextOp.self, forKey: .op),
          try container.decode(String.self, forKey: .value)
        )
      case Kind.episodeTranscript.rawValue:
        self = .episodeTranscript(
          try container.decode(TextOp.self, forKey: .op),
          try container.decode(String.self, forKey: .value)
        )
      case Kind.podcastText.rawValue:
        self = .podcastText(
          try container.decode(TextField.self, forKey: .field),
          try container.decode(TextOp.self, forKey: .op),
          try container.decode(String.self, forKey: .value)
        )
      case Kind.state.rawValue:
        self = .state(try container.decode(StateCondition.self, forKey: .value))
      case Kind.tag.rawValue:
        self = .tag(try container.decode(TagCondition.self, forKey: .tag))
      case Kind.duration.rawValue:
        self = .duration(
          minSeconds: try container.decodeIfPresent(Int.self, forKey: .minSeconds),
          maxSeconds: try container.decodeIfPresent(Int.self, forKey: .maxSeconds)
        )
      case Kind.publishDate.rawValue:
        self = .publishDate(
          try container.decode(PublishDateOp.self, forKey: .op),
          days: try container.decode(Int.self, forKey: .days)
        )
      default:
        throw DecodingError.dataCorruptedError(
          forKey: .kind,
          in: container,
          debugDescription: "Unknown SmartListFilter.Condition kind '\(kind)'"
        )
      }
    }

    public func encode(to encoder: any Encoder) throws {
      var container = encoder.container(keyedBy: CodingKeys.self)
      switch self {
      case .episodeText(let field, let op, let value):
        try container.encode(Kind.episodeText.rawValue, forKey: .kind)
        try container.encode(field, forKey: .field)
        try container.encode(op, forKey: .op)
        try container.encode(value, forKey: .value)
      case .episodeTranscript(let op, let value):
        try container.encode(Kind.episodeTranscript.rawValue, forKey: .kind)
        try container.encode(op, forKey: .op)
        try container.encode(value, forKey: .value)
      case .podcastText(let field, let op, let value):
        try container.encode(Kind.podcastText.rawValue, forKey: .kind)
        try container.encode(field, forKey: .field)
        try container.encode(op, forKey: .op)
        try container.encode(value, forKey: .value)
      case .state(let state):
        try container.encode(Kind.state.rawValue, forKey: .kind)
        try container.encode(state, forKey: .value)
      case .tag(let tag):
        try container.encode(Kind.tag.rawValue, forKey: .kind)
        try container.encode(tag, forKey: .tag)
      case .duration(let minSeconds, let maxSeconds):
        try container.encode(Kind.duration.rawValue, forKey: .kind)
        try container.encodeIfPresent(minSeconds, forKey: .minSeconds)
        try container.encodeIfPresent(maxSeconds, forKey: .maxSeconds)
      case .publishDate(let op, let days):
        try container.encode(Kind.publishDate.rawValue, forKey: .kind)
        try container.encode(op, forKey: .op)
        try container.encode(days, forKey: .days)
      }
    }

    // Whether this condition references `tag` in either tag scope.
    public func references(_ tag: Tag.ID) -> Bool {
      switch self {
      case .tag(let condition):
        switch condition {
        case .hasTag(let id), .doesNotHaveTag(let id):
          return id == tag
        case .hasAnyTag, .hasNoTags:
          return false
        }
      case .episodeText, .episodeTranscript, .podcastText, .state, .duration, .publishDate:
        return false
      }
    }
  }

  // Drops any condition naming `tag` from the top group and every nested
  // group; an emptied nested group is removed entirely, and an emptied top
  // group falls back to match-all (the engine treats empty top + no groups as
  // no-op).
  public func removingTag(_ tag: Tag.ID) -> SmartListFilter {
    var result = self
    result.conditions.removeAll { $0.references(tag) }
    result.groups = result.groups.compactMap { group in
      var group = group
      group.conditions.removeAll { $0.references(tag) }
      return group.conditions.isEmpty ? nil : group
    }
    return result
  }

  // MARK: - DatabaseValueConvertible

  // Bridges the filter to the smartList.filter TEXT column as JSON. GRDB's Codable
  // record encoding prefers DatabaseValueConvertible over nested-JSON, so the
  // filter stores and reloads through this single, self-contained path.
  public var databaseValue: DatabaseValue {
    do {
      return String(decoding: try JSONEncoder().encode(self), as: UTF8.self).databaseValue
    } catch {
      Self.log.caughtError("Failed to encode SmartListFilter to JSON", error)
      return .null
    }
  }

  public static func fromDatabaseValue(_ dbValue: DatabaseValue) -> SmartListFilter? {
    guard let string = String.fromDatabaseValue(dbValue) else { return nil }
    do {
      return try JSONDecoder().decode(SmartListFilter.self, from: Data(string.utf8))
    } catch {
      log.caughtError("Failed to decode SmartListFilter from JSON", error)
      return nil
    }
  }
}
