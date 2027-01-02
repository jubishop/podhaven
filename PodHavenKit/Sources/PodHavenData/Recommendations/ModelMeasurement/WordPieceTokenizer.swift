// Copyright Justin Bishop, 2026

import Foundation

// Splits text into the token IDs that BERT's uncased models read: lowercase, without accents, each word cut into the
// longest pieces the vocabulary holds.
package struct WordPieceTokenizer: Sendable {
  package enum VocabularyError: Error {
    case missingToken(String)
  }

  private enum ScalarKind {
    case ignored
    case space
    case standalone
    case word
  }

  private static let maximumWordLength = 100
  private static let continuationPrefix = "##"

  private let ids: [String: Int32]
  private let longestPiece: Int
  private let firstID: Int32
  private let lastID: Int32
  private let unknownID: Int32

  // The vocabulary holds one token per line, whose line number is its ID.
  package init(vocabulary: String) throws {
    var ids: [String: Int32] = [:]
    var longestPiece = 0
    for (id, token) in vocabulary.split(separator: "\n").enumerated() {
      ids[String(token)] = Int32(id)
      longestPiece = max(longestPiece, token.unicodeScalars.count)
    }
    self.ids = ids
    self.longestPiece = longestPiece

    func id(of token: String) throws -> Int32 {
      guard let id = ids[token] else { throw VocabularyError.missingToken(token) }
      return id
    }
    firstID = try id(of: "[CLS]")
    lastID = try id(of: "[SEP]")
    unknownID = try id(of: "[UNK]")
  }

  // Stops reading once it has `limit` IDs, the first and last tokens included.
  package func tokenIDs(for text: String, limit: Int) -> [Int32] {
    var result = [firstID]
    var word = String.UnicodeScalarView()
    for scalar in text.unicodeScalars where result.count < limit - 1 {
      switch kind(of: scalar) {
      case .ignored:
        continue
      case .space:
        result += wordIDs(for: word)
        word = String.UnicodeScalarView()
      case .standalone:
        result += wordIDs(for: word) + pieceIDs(for: [scalar])
        word = String.UnicodeScalarView()
      case .word:
        word.append(scalar)
      }
    }
    result += wordIDs(for: word)
    return result.prefix(limit - 1) + [lastID]
  }

  private func wordIDs(for word: String.UnicodeScalarView) -> [Int32] {
    guard !word.isEmpty else { return [] }
    let normalized = String(word).lowercased().decomposedStringWithCanonicalMapping.unicodeScalars
    var result: [Int32] = []
    var part: [Unicode.Scalar] = []
    for scalar in normalized where scalar.properties.generalCategory != .nonspacingMark {
      if isPunctuation(scalar) {
        result += pieceIDs(for: part) + pieceIDs(for: [scalar])
        part = []
      } else {
        part.append(scalar)
      }
    }
    return result + pieceIDs(for: part)
  }

  // A word with any part the vocabulary lacks is unknown as a whole.
  private func pieceIDs(for word: [Unicode.Scalar]) -> [Int32] {
    guard !word.isEmpty else { return [] }
    guard word.count <= Self.maximumWordLength else { return [unknownID] }
    var result: [Int32] = []
    var start = 0
    while start < word.count {
      guard let piece = longestPiece(of: word, from: start) else { return [unknownID] }
      result.append(piece.id)
      start = piece.end
    }
    return result
  }

  private func longestPiece(of word: [Unicode.Scalar], from start: Int) -> (id: Int32, end: Int)? {
    var end = min(word.count, start + longestPiece)
    while end > start {
      var piece = start == 0 ? "" : Self.continuationPrefix
      piece.unicodeScalars.append(contentsOf: word[start..<end])
      if let id = ids[piece] { return (id, end) }
      end -= 1
    }
    return nil
  }

  private func kind(of scalar: Unicode.Scalar) -> ScalarKind {
    switch scalar {
    case "\t", "\n", "\r", " ": return .space
    case "\u{FFFD}": return .ignored
    case _ where scalar.isASCII:
      return scalar.value < 0x20 || scalar.value == 0x7F ? .ignored : .word
    default: break
    }
    switch scalar.properties.generalCategory {
    case .control, .format, .privateUse, .unassigned: return .ignored
    case .spaceSeparator, .lineSeparator, .paragraphSeparator: return .space
    default: return isChineseCharacter(scalar) ? .standalone : .word
    }
  }

  private func isPunctuation(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar.value {
    case 33...47, 58...64, 91...96, 123...126: return true
    case ..<128: return false
    default: break
    }
    switch scalar.properties.generalCategory {
    case .connectorPunctuation, .dashPunctuation, .openPunctuation, .closePunctuation,
      .initialPunctuation, .finalPunctuation, .otherPunctuation:
      return true
    default:
      return false
    }
  }

  private func isChineseCharacter(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar.value {
    case 0x4E00...0x9FFF, 0x3400...0x4DBF, 0x20000...0x2A6DF, 0x2A700...0x2B73F,
      0x2B740...0x2B81F, 0x2B820...0x2CEAF, 0xF900...0xFAFF, 0x2F800...0x2FA1F:
      return true
    default:
      return false
    }
  }
}
