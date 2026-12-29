// Copyright Justin Bishop, 2026

import SwiftUI
import UIKit

// For a file that takes time to make. ShareLink asks for its file representation
// while the sheet opens, holding the main thread, and asks again if it's slow.
struct ShareSheet: UIViewControllerRepresentable {
  let url: URL

  func makeUIViewController(context: Context) -> UIActivityViewController {
    UIActivityViewController(activityItems: [url], applicationActivities: nil)
  }

  func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
