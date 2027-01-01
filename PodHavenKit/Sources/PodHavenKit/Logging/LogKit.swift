// Copyright Justin Bishop, 2025

import Foundation
public import Logging

public enum LogKit {
  // MARK: - LogHandler Helpers

  private static let labelSeparator = "/"

  public static func merge(
    handler: Logger.Metadata,
    provider: Logger.MetadataProvider?,
    oneOff: Logger.Metadata?
  ) -> Logger.Metadata {
    var merged = handler
    if let provider { merged.merge(provider.get()) { (_, new) in new } }
    if let oneOff { merged.merge(oneOff) { (_, new) in new } }
    return merged
  }

  public static func destructureLabel(from label: String) -> (subsystem: String, category: String) {
    let parts = label.split(separator: labelSeparator).map(String.init)
    Assert.precondition(parts.count == 2, "Invalid label format: \(label)")

    return (parts[safe: 0] ?? "", parts[safe: 1] ?? "")
  }

  // MARK: - Formatting Helpers

  public static func buildLabel(subsystem: String, category: String) -> String {
    "\(subsystem)\(labelSeparator)\(category)"
  }
}
