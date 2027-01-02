// Copyright Justin Bishop, 2026

public import GRDB

// External-content title and description mirrors kept in sync with `episode`
// and `podcast`. Their rowids equal the source ids.

public enum EpisodeFTS: TableRecord {
  public static let databaseTableName = "episode_fts"
}

// Flattened timed-segment text kept in sync with `episode.transcript`. Its
// rowid equals the episode id.
public enum EpisodeTranscriptFTS: TableRecord {
  public static let databaseTableName = "episode_transcript_fts"
}

public enum PodcastFTS: TableRecord {
  public static let databaseTableName = "podcast_fts"
}
