// Copyright Justin Bishop, 2026

public import Foundation
public import GRDB

public struct CachedAudioContent: Codable, FetchableRecord, PersistableRecord, Equatable, Sendable {
  public static let databaseTableName = "cachedAudioContent"
  public let filename: String
  public let generation: String
  public var detectorVersion: Int?
  public var analysis: Data?
  public var failureCount: Int

  public init(
    filename: String,
    generation: String,
    detectorVersion: Int? = nil,
    analysis: Data? = nil,
    failureCount: Int = 0
  ) {
    self.filename = filename
    self.generation = generation
    self.detectorVersion = detectorVersion
    self.analysis = analysis
    self.failureCount = failureCount
  }

  public var map: SilenceMap? {
    get throws {
      guard detectorVersion == SilenceMap.detectorVersion, let analysis else { return nil }
      guard analysis.count <= 8_000_000 else { throw SilenceAnalysisError.invalidAudio }
      let map = try JSONDecoder().decode(SilenceMap.self, from: analysis)
      guard map.isValid else { throw SilenceAnalysisError.invalidAudio }
      return map
    }
  }
}
