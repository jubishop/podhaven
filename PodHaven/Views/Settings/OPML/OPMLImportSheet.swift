// Copyright Justin Bishop, 2025

import FactoryKit
import OrderedCollections
import PodHavenKit
import SwiftUI

struct OPMLImportSheet: View {
  private let viewModel: OPMLViewModel
  private let opmlFile: OPMLFile

  init(viewModel: OPMLViewModel, opmlFile: OPMLFile) {
    self.viewModel = viewModel
    self.opmlFile = opmlFile
  }

  var body: some View {
    Text(opmlFile.title)
      .font(.headline)
      .padding([.top])

    if opmlFile.skippedCount > 0 {
      Text(
        """
        Skipped \(opmlFile.skippedCount) \(opmlFile.skippedCount == 1 ? "entry" : "entries") \
        without a usable feed URL
        """
      )
      .font(.subheadline)
      .foregroundStyle(.muted)
      .multilineTextAlignment(.center)
      .padding([.horizontal])
    }

    switch opmlFile.phase {
    case .reviewing:
      Text(
        """
        Importing subscribes you to \(opmlFile.waiting.count) \
        \(opmlFile.waiting.count == 1 ? "podcast" : "podcasts") from this list.
        """
      )
      .font(.subheadline)
      .multilineTextAlignment(.center)
      .padding([.horizontal])

      HStack {
        Button("Cancel") {
          viewModel.stopDownloading()
        }
        .buttonStyle(.bordered)
        .frame(maxWidth: .infinity)

        Button("Import") {
          Task { await viewModel.importFeeds() }
        }
        .buttonStyle(.borderedProminent)
        .disabled(opmlFile.waiting.isEmpty)
        .frame(maxWidth: .infinity)
      }
      .padding([.horizontal])

    case .importing:
      HStack {
        Group {
          if opmlFile.inProgressCount == 0 {
            Button("Lets Go") {
              viewModel.finishedDownloading()
            }
          } else {
            Button(opmlFile.finished.count > 0 ? "Stop" : "Cancel") {
              viewModel.stopDownloading()
            }
          }
        }
        .buttonStyle(.bordered)
        .frame(maxWidth: .infinity)

        CircularProgressView(
          totalAmount: Double(opmlFile.totalCount),
          colorAmounts: [
            .green: Double(opmlFile.finished.count),
            .blue: Double(opmlFile.downloading.count),
            .red: Double(opmlFile.failed.count),
          ]
        )
        .frame(maxWidth: .infinity)
      }
      .padding([.horizontal])
    }

    List {
      OPMLImportSheetSection(outlines: opmlFile.downloading.elements)
      OPMLImportSheetSection(outlines: opmlFile.waiting.elements)
      OPMLImportSheetSection(outlines: opmlFile.failed.elements)
      OPMLImportSheetSection(outlines: opmlFile.finished.elements)
    }
    .interactiveDismissDisabled(true)
  }
}
