// Copyright Justin Bishop, 2026

import Foundation
import Testing

@testable import PodHaven

@Suite("of WordPieceTokenizer")
struct WordPieceTokenizerTests {
  private let tokenizer: WordPieceTokenizer

  init() throws {
    let folder = try #require(Bundle.main.url(forResource: "BGESmall", withExtension: nil))
    tokenizer = try WordPieceTokenizer(
      vocabulary: String(contentsOf: folder.appending(path: "vocab.txt"), encoding: .utf8)
    )
  }

  // The IDs come from the model's original tokenizer.
  @Test(
    "text becomes the IDs the model was trained on",
    arguments: [
      ("", [101, 102]),
      (
        "Hello, World! It's 2026.",
        [101, 7592, 1010, 2088, 999, 2009, 1005, 1055, 16798, 2575, 1012, 102]
      ),
      (
        "Café déjà-vu — naïve résumé",
        [101, 7668, 2139, 3900, 1011, 24728, 1517, 15743, 13746, 102]
      ),
      ("東京 podcast 日本語", [101, 1879, 1755, 16110, 1864, 1876, 1950, 102]),
      (
        "unaffable electroencephalographically",
        [101, 14477, 20961, 3468, 16175, 10127, 21890, 21197, 20721, 3973, 102]
      ),
      (
        "🎙️ Episode #12: \"Who's there?\" (Part 2/3) $5 & 100%",
        [
          101, 100, 2792, 1001, 2260, 1024, 1000, 2040, 1005, 1055, 2045, 1029, 1000, 1006, 2112,
          1016, 1013, 1017, 1007, 1002, 1019, 1004, 2531, 1003, 102,
        ]
      ),
      (String(repeating: "x", count: 101) + " ok", [101, 100, 7929, 102]),
      (
        "한국어 İstanbul ǅ ß",
        [101, 1469, 30006, 30021, 29991, 30014, 30020, 29999, 30008, 9960, 100, 1096, 102]
      ),
      ("a\u{200B}b\u{AD}c\u{FFFD}d\te\u{A0}f", [101, 5925, 2094, 1041, 1042, 102]),
      (
        "naïve…“quotes” – dash/slash_under^caret`tick`",
        [
          101, 15743, 1529, 1523, 16614, 1524, 1516, 11454, 1013, 18296, 1035, 2104, 1034, 2729,
          2102, 1036, 16356, 1036, 102,
        ]
      ),
    ] as [(String, [Int32])]
  )
  func matchesOriginalTokenizer(text: String, ids: [Int32]) {
    #expect(tokenizer.tokenIDs(for: text, limit: 512) == ids)
  }

  @Test("long text is cut at the limit and still ends with the last token")
  func cutsLongText() {
    let sentence = "The history of science follows people who asked how the world works. "
    let text = String(repeating: sentence, count: 60)

    #expect(tokenizer.tokenIDs(for: text, limit: 1_000).count == 782)
    let cut = tokenizer.tokenIDs(for: text, limit: 512)
    #expect(cut.count == 512)
    #expect(cut.suffix(3) == [2381, 1997, 102])
  }

  @Test("a vocabulary without the model's special tokens is refused")
  func refusesIncompleteVocabulary() {
    #expect(throws: WordPieceTokenizer.VocabularyError.self) {
      try WordPieceTokenizer(vocabulary: "hello\nworld")
    }
  }
}
