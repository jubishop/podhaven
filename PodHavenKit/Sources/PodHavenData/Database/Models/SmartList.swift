// Copyright Justin Bishop, 2026

public import Foundation
public import GRDB
import SavedMacro
public import Tagged

public struct UnsavedSmartList: Identifiable, Savable {
  // MARK: - Identifiable

  // An unsaved row has no database id yet, so the value is its own identity.
  public var id: Self { self }

  // MARK: - Data

  public static let databaseTableName: String = "smartList"

  // `let` so the init's trim/blank guard can't be bypassed by later mutation.
  public let title: String
  public var filter: SmartListFilter
  public var displayOrder: Int
  public var sortMethod: SmartListSortMethod
  public var showUnreadBadge: Bool
  // When true the list always shows podcast artwork; when false it shows the
  // episode-specific artwork when one exists. Mirrors the per-Queue setting.
  public var alwaysShowPodcastImage: Bool
  public var icon: LucideIcon
  // Unread-badge watermark: the highest episode id this list has "seen". A high-
  // water threshold, not a live reference (the episode may later be deleted; the
  // AUTOINCREMENT id is never reused). Repo-managed, not user-editable. 0 means
  // nothing seen yet, so every episode (ids start at 1) counts as new.
  public var lastSeenEpisodeId: Episode.ID

  public init(
    title: String,
    filter: SmartListFilter,
    displayOrder: Int,
    sortMethod: SmartListSortMethod = .newestFirst,
    showUnreadBadge: Bool = true,
    alwaysShowPodcastImage: Bool = false,
    icon: LucideIcon = .listMusic,
    lastSeenEpisodeId: Episode.ID = 0
  ) throws {
    let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      throw DatabaseError(message: "Smart List title cannot be empty")
    }
    self.title = trimmed
    self.filter = filter
    self.displayOrder = displayOrder
    self.sortMethod = sortMethod
    self.showUnreadBadge = showUnreadBadge
    self.alwaysShowPodcastImage = alwaysShowPodcastImage
    self.icon = icon
    self.lastSeenEpisodeId = lastSeenEpisodeId
  }

  // MARK: - Stringable / Searchable

  public var toString: String { title }
  public var searchableString: String { title }
}

@Saved<UnsavedSmartList>
public struct SmartList: Saved {
  // MARK: - Columns

  public enum Columns {
    public static let id = Column("id")
    public static let title = Column("title")
    public static let filter = Column("filter")
    public static let displayOrder = Column("displayOrder")
    public static let sortMethod = Column("sortMethod")
    public static let showUnreadBadge = Column("showUnreadBadge")
    public static let alwaysShowPodcastImage = Column("alwaysShowPodcastImage")
    public static let icon = Column("icon")
    public static let lastSeenEpisodeId = Column("lastSeenEpisodeId")
    public static let creationDate = Column("creationDate")
  }

  // MARK: - Derived Passthroughs

  public var title: String { unsaved.title }
  public var filter: SmartListFilter { unsaved.filter }
  public var displayOrder: Int { unsaved.displayOrder }
  public var sortMethod: SmartListSortMethod { unsaved.sortMethod }
  public var showUnreadBadge: Bool { unsaved.showUnreadBadge }
  public var alwaysShowPodcastImage: Bool { unsaved.alwaysShowPodcastImage }
  public var icon: LucideIcon { unsaved.icon }
  public var lastSeenEpisodeId: Episode.ID { unsaved.lastSeenEpisodeId }
}

// MARK: - DerivableRequest

extension DerivableRequest<SmartList> {
  public func orderedByDisplay() -> Self {
    order(SmartList.Columns.displayOrder.asc, SmartList.Columns.id.asc)
  }
}
