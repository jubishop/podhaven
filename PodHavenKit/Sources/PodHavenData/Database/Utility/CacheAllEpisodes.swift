// Copyright Justin Bishop, 2025

import Foundation
public import GRDB

public enum CacheAllEpisodes: String, Codable, DatabaseValueConvertible, Sendable {
  case never
  case cache
  case save
}
