// Copyright Justin Bishop, 2027

import FactoryKit
import PodHavenData

// Lets the app's tests try the tokenizer on the vocabulary in the app's bundle.
public enum BGESmallTokenizer {
  public static func tokenIDs(for text: String, limit: Int) throws -> [Int32] {
    try WordPieceTokenizer(vocabulary: Container.shared.loadBGESmallVocabulary()())
      .tokenIDs(for: text, limit: limit)
  }
}
