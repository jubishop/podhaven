// Copyright Justin Bishop, 2026

public import Foundation

public struct DescriptionBlock: Equatable, Sendable {
  package let content: AttributedString
  package let continuesOnNextBlock: Bool

  public var text: AttributedString {
    let characters = content.characters
    guard continuesOnNextBlock, characters.last?.isNewline == true else { return content }
    // The next row replaces the final line break.
    return AttributedString(content[..<characters.index(before: characters.endIndex)])
  }
}
