// Copyright Justin Bishop, 2026

public import Foundation
import Logging
import PodHavenKit

public struct PublisherTranscriptReference: Codable, Hashable, Sendable {
  private static let log = Log.as(LogSubsystem.Feed.podcast)

  public enum Format: Int, Sendable {
    case json
    case webVTT
    case subRip
  }

  public let url: URL
  public let mimeType: String
  public let language: String?

  public init(url: URL, mimeType: String, language: String?) {
    self.url = url
    self.mimeType = mimeType
    self.language = language
  }

  enum CodingKeys: String, CodingKey {
    case url
    case mimeType = "type"
    case language
  }

  public var format: Format? {
    switch mimeType
      .split(separator: ";", maxSplits: 1)
      .first?
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .lowercased()
    {
    case "application/json":
      return .json
    case "text/vtt":
      return .webVTT
    case "application/srt", "application/x-subrip":
      return .subRip
    default:
      return nil
    }
  }

  public func normalized(defaultLanguage: String?) throws -> Self {
    let normalizedLanguage = language?
      .trimmingCharacters(in: .whitespacesAndNewlines)
    let normalizedDefaultLanguage = defaultLanguage?
      .trimmingCharacters(in: .whitespacesAndNewlines)
    let effectiveLanguage: String?
    if let normalizedLanguage, !normalizedLanguage.isEmpty {
      effectiveLanguage = normalizedLanguage
    } else if let normalizedDefaultLanguage, !normalizedDefaultLanguage.isEmpty {
      effectiveLanguage = normalizedDefaultLanguage
    } else {
      effectiveLanguage = nil
    }
    return Self(
      url: try url.convertToHTTPSURL(),
      mimeType: mimeType.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
      language: effectiveLanguage
    )
  }

  public static func canonicalized(
    _ references: [Self],
    defaultLanguage: String?
  ) -> [Self] {
    let preferredLanguage = defaultLanguage?
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .replacingOccurrences(of: "_", with: "-")
      .lowercased()
    let preferredLanguageCode = preferredLanguage?
      .split(separator: "-", maxSplits: 1)
      .first
    let languageRank = { (language: String?) -> Int in
      guard let preferredLanguage, !preferredLanguage.isEmpty else { return 0 }
      let normalizedLanguage = language?
        .replacingOccurrences(of: "_", with: "-")
        .lowercased()
      if normalizedLanguage == preferredLanguage { return 0 }
      if normalizedLanguage?.split(separator: "-", maxSplits: 1).first
        == preferredLanguageCode
      {
        return 1
      }
      return 2
    }
    var seen = Set<Self>()
    return
      references
      .compactMap { reference in
        do {
          return try reference.normalized(defaultLanguage: defaultLanguage)
        } catch {
          Self.log.caughtError(
            "Ignoring invalid publisher transcript URL: \(reference.url)",
            error,
            level: .info
          )
          return nil
        }
      }
      .filter { seen.insert($0).inserted }
      .sorted { lhs, rhs in
        let lhsKey = (
          languageRank(lhs.language),
          lhs.format?.rawValue ?? Int.max,
          lhs.url.absoluteString,
          lhs.mimeType,
          lhs.language ?? ""
        )
        let rhsKey = (
          languageRank(rhs.language),
          rhs.format?.rawValue ?? Int.max,
          rhs.url.absoluteString,
          rhs.mimeType,
          rhs.language ?? ""
        )
        return lhsKey < rhsKey
      }
  }

  public static func jsonString(for references: [Self]) throws -> String? {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    return String(decoding: try encoder.encode(references), as: UTF8.self)
  }

  public static func jsonString(for reference: Self?) throws -> String? {
    guard let reference else { return nil }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    return String(decoding: try encoder.encode(reference), as: UTF8.self)
  }

  public static func decodeReferences(from json: String?) throws -> [Self] {
    guard let json else { return [] }
    return try JSONDecoder().decode([Self].self, from: Data(json.utf8))
  }

  public static func decodeReference(from json: String?) throws -> Self? {
    guard let json else { return nil }
    return try JSONDecoder().decode(Self.self, from: Data(json.utf8))
  }
}

public struct PublisherTranscriptImport: Sendable {
  public let transcript: Transcript
  public let source: PublisherTranscriptReference

  public init(transcript: Transcript, source: PublisherTranscriptReference) {
    self.transcript = transcript
    self.source = source
  }
}
