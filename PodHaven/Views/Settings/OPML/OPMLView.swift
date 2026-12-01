// Copyright Justin Bishop, 2025

import FactoryKit
import SwiftUI
import UniformTypeIdentifiers

struct OPMLView: View {
  @InjectedObservable(\.opmlViewModel) private var viewModel

  var body: some View {
    Form {
      Section("Import") {
        Button("Import OPML") {
          viewModel.opmlImporting = true
        }
      }

      Section("Export") {
        ShareLink(
          item: PodcastOPML.ExportItem(),
          preview: SharePreview(
            "PodHaven Subscriptions",
            image: Image("AppIconImage")
          ),
          label: { AppIcon.exportOPML.label }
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

#if DEBUG
#Preview {
  OPMLView()
    .preview()
}
#endif
