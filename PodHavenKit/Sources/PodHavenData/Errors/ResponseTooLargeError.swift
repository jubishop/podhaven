// Copyright Justin Bishop, 2026

public import Foundation

public struct ResponseTooLargeError: Error, LocalizedError, Sendable {
  let byteLimit: Int
  let responseURL: URL

  public var errorDescription: String? {
    """
    The response from \(responseURL.absoluteString) is larger than \
    \(Int64(byteLimit).formatted(.byteCount(style: .memory))).
    """
  }
}
