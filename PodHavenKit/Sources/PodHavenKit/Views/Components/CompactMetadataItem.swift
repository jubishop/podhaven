// Copyright Justin Bishop, 2025

#if canImport(UIKit)
import Foundation
public import SwiftUI

public struct CompactMetadataItem: View {
  public let appIcon: AppIcon
  public let value: String

  public init(appIcon: AppIcon, value: String) {
    self.appIcon = appIcon
    self.value = value
  }

  public var body: some View {
    HStack(spacing: 4) {
      appIcon.image
        .foregroundStyle(.secondary)
      Text(value)
        .foregroundStyle(.muted)
        .lineLimit(1)
        .minimumScaleFactor(0.5)
    }
  }
}
#endif
