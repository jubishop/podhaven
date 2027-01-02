// Copyright Justin Bishop, 2025

import FactoryKit
import PodHavenData
import PodHavenKit
import SwiftUI
import UniformTypeIdentifiers

struct OPMLView: View {
  @InjectedObservable(\.opmlViewModel) private var viewModel

  var body: some View {
    Form {
      TitledSection("Import") {
        Button("Import OPML") {
          viewModel.opmlImporting = true
        }
        .foregroundStyle(.accentText)
      }

      TitledSection("Export") {
        ShareLink(
          item: PodcastOPML.ExportItem(),
          preview: SharePreview(
            "PodHaven Subscriptions",
            image: Image("AppIconImage")
          ),
          label: { AppIcon.exportOPML.label.foregroundStyle(.accentText) }
        )
      }
    }
    .navigationTitle("OPML")
    .fileImporter(
      isPresented: $viewModel.opmlImporting,
      allowedContentTypes: [PodcastOPML.contentType, .xml],
      onCompletion: { result in
        viewModel.opmlFileImporterCompletion(result)
      }
    )
  }
}
