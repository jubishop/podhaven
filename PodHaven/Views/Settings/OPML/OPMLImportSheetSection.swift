// Copyright Justin Bishop, 2025

import PodHavenData
import PodHavenKit
import SwiftUI

struct OPMLImportSheetSection: View {
  static let maxVisibleRows = 100

  private let outlines: ArraySlice<OPMLOutline>
  private let hiddenCount: Int
  private let status: OPMLOutline.Status

  init(outlines: [OPMLOutline]) {
    self.outlines = outlines.prefix(Self.maxVisibleRows)
    hiddenCount = outlines.count - self.outlines.count
    if let first = outlines.first {
      status = first.status
    } else {
      status = .finished
    }
  }

  private var title: LocalizedStringKey {
    switch status {
    case .failed: "Failed"
    case .waiting: "Waiting"
    case .downloading: "Downloading"
    case .finished: "Finished"
    }
  }

  var body: some View {
    if outlines.isEmpty {
      EmptyView()
    } else {
      Section {
        ForEach(outlines) { outline in
          HStack {
            Text(outline.text)
            Spacer()
            switch status {
            case .failed:
              AppIcon.failed.label
                .labelStyle(.iconOnly)
            case .waiting:
              AppIcon.waiting.label
                .labelStyle(.iconOnly)
            case .downloading:
              AppIcon.downloadEpisode
                .label("Downloading")
                .labelStyle(.iconOnly)
            case .finished:
              AppIcon.episodeFinished.label
                .labelStyle(.iconOnly)
            }
          }
        }
      } header: {
        Text(title)
          .foregroundStyle(.muted)
      } footer: {
        if hiddenCount > 0 {
          Text("\(hiddenCount) more")
            .foregroundStyle(.muted)
        }
      }
    }
  }
}
