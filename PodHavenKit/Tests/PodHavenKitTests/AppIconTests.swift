// Copyright Justin Bishop, 2027

import CoreGraphics
import Foundation
import PodHavenKit
import SwiftUI
import Testing

@Suite("of AppIcon tests")
@MainActor struct AppIconTests {
  @Test("a label shows its text as given, not as Markdown")
  func labelShowsItsTextAsGiven() throws {
    let text = "*Calm* `Calm` https://example.com/feed?name=*my*"
    let asGiven = try pixels(of: label(Text(verbatim: text)))
    try #require(try pixels(of: label(Text(LocalizedStringKey(text)))) != asGiven)

    #expect(try pixels(of: AppIcon.tag.label(text)) == asGiven)
    #expect(try pixels(of: AppIcon.tag.rawLabel(text)) == asGiven)
    #expect(try pixels(of: AppIcon.tag.labelButton(text) {}) == asGiven)
  }

  private func label(_ text: Text) -> some View {
    Label {
      text
    } icon: {
      AppIcon.tag.rawImage
    }
  }

  // Only the text differs between these views, so the icon is left out.
  private func pixels(of view: some View) throws -> Data {
    let renderer = ImageRenderer(
      content: view.labelStyle(.titleOnly).buttonStyle(.plain).fixedSize()
    )
    let image = try #require(renderer.cgImage)
    return try #require(image.dataProvider?.data) as Data
  }
}
