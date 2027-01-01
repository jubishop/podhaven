// Copyright Justin Bishop, 2025

import Foundation
public import Logging

public protocol LogCategorizable: Sendable {
  var subsystem: String { get }
  var category: String { get }
  var level: Logger.Level { get }
}

extension LogCategorizable {
  public var subsystem: String { String(describing: type(of: self)) }
  public var level: Logger.Level { .debug }
}

extension LogCategorizable where Self: RawRepresentable, RawValue == String {
  public var category: String { rawValue }
}
