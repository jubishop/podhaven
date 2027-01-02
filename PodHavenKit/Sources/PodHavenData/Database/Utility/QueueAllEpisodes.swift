// Copyright Justin Bishop, 2025

import Foundation
public import GRDB

public enum QueueAllEpisodes: String, Codable, DatabaseValueConvertible, Sendable {
  case never
  case onBottom
  case onTop
}
