// Copyright Justin Bishop, 2026

public import Foundation
public import GRDB
import SavedMacro
public import Tagged

public struct UnsavedTag: Identifiable, Savable {
  // MARK: - Identifiable

  public var id: String { name }

  // MARK: - Data

  public static let databaseTableName: String = "tag"

  public let name: String
  public var icon: LucideIcon

  public init(name: String, icon: LucideIcon = .tag) throws {
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      throw DatabaseError(message: "Tag name cannot be empty")
    }
    self.name = trimmed
    self.icon = icon
  }

  // MARK: - Stringable / Searchable

  public var toString: String { name }
  public var searchableString: String { name }
}

@Saved<UnsavedTag>
public struct Tag: Saved {
  // MARK: - Associations

  static let episodeTags = hasMany(EpisodeTag.self)
  public static let episodes = hasMany(
    Episode.self,
    through: episodeTags,
    using: EpisodeTag.episode
  )
  public static let podcastTags = hasMany(PodcastTag.self)
  public static let podcasts = hasMany(
    Podcast.self,
    through: podcastTags,
    using: PodcastTag.podcast
  )

  // MARK: - Columns

  public enum Columns {
    public static let id = Column("id")
    public static let name = Column("name")
    public static let icon = Column("icon")
    public static let creationDate = Column("creationDate")
  }

  // MARK: - Derived Passthroughs

  public var name: String { unsaved.name }
  public var icon: LucideIcon { unsaved.icon }
}

// MARK: - DerivableRequest

extension DerivableRequest<Tag> {
  public func orderedByName() -> Self {
    order { $0.name.collating(.nocase) }
  }
}
