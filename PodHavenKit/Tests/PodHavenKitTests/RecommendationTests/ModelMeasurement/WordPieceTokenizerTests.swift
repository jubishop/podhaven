// Copyright Justin Bishop, 2026

import PodHavenData
import Testing

@Suite("of WordPieceTokenizer")
struct WordPieceTokenizerTests {
  @Test("a vocabulary without the model's special tokens is refused")
  func refusesIncompleteVocabulary() {
    #expect(throws: WordPieceTokenizer.VocabularyError.self) {
      try WordPieceTokenizer(vocabulary: "hello\nworld")
    }
  }
}
