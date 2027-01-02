// Copyright Justin Bishop, 2026

public import Foundation

public struct HTTPStatusError: Error, LocalizedError, Sendable {
  public let statusCode: Int
  package let responseURL: URL

  public var errorDescription: String? {
    "The server returned HTTP \(statusCode) for \(responseURL.absoluteString)."
  }
}
