// Copyright Justin Bishop, 2026

import FactoryKit
import SwiftUI
import UIKit

extension Container {
  var shareController: Factory<@MainActor (URL) -> UIViewController> {
    Factory(self) {
      { url in UIActivityViewController(activityItems: [url], applicationActivities: nil) }
    }
    .scope(.cached)
  }
}

// For a file that takes time to make. ShareLink asks for its file representation
// while the sheet opens, holding the main thread, and asks again if it's slow.
struct ShareSheet: UIViewControllerRepresentable {
  @DynamicInjected(\.shareController) private var shareController

  let url: URL

  func makeUIViewController(context: Context) -> UIViewController {
    shareController(url)
  }

  func updateUIViewController(_ controller: UIViewController, context: Context) {}
}
