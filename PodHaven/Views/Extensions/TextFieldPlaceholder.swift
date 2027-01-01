// Copyright Justin Bishop, 2027

import PodHavenKit
import SwiftUI

extension TextField where Label == Text {
  // The system draws a title or an unstyled prompt in a gray far below a 4.5:1 contrast.
  init(placeholder: String, text: Binding<String>, axis: Axis = .horizontal) {
    self.init(
      placeholder,
      text: text,
      prompt: Text(placeholder).foregroundStyle(.muted),
      axis: axis
    )
  }
}
