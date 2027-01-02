// Copyright Justin Bishop, 2025

import Foundation
public import GRDB

public protocol Savable:
  Codable,
  Hashable,
  FetchableRecord,
  PersistableRecord,
  Searchable,
  Sendable,
  Stringable
{}
