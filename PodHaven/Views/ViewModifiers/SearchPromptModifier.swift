// Copyright Justin Bishop, 2027

import PodHavenKit
import SwiftUI
import UIKit

extension View {
  // `searchable` ignores a style on its prompt, and the system's gray falls short of a 4.5:1 contrast.
  // Attach this to the searchable content, inside its navigation stack.
  func mutedSearchPrompt() -> some View {
    background(SearchPromptMuter())
  }
}

private struct SearchPromptMuter: UIViewControllerRepresentable {
  func makeUIViewController(context: Context) -> Controller { Controller() }
  func updateUIViewController(_ controller: Controller, context: Context) {}

  final class Controller: UIViewController {
    override func viewIsAppearing(_ animated: Bool) {
      super.viewIsAppearing(animated)

      let screen = sequence(first: self as UIViewController, next: \.parent)
        .first { $0.parent is UINavigationController }
      guard let field = screen?.navigationItem.searchController?.searchBar.searchTextField,
        let prompt = field.attributedPlaceholder
      else { return }

      let muted = NSMutableAttributedString(attributedString: prompt)
      muted.addAttribute(
        .foregroundColor,
        value: UIColor(Color.muted),
        range: NSRange(location: 0, length: muted.length)
      )
      field.attributedPlaceholder = muted
    }
  }
}
