// Copyright Justin Bishop, 2025

public import Foundation

public enum ShareExtensionError: Error, LocalizedError {
  case urlSchemeMissing
  case invalidURLScheme
  case noInputItems
  case noURLFound
  case urlLoadingFailed(any Error)
  case itemNotURL
  case fileSizeUnavailable
  case fileTooLarge(Int)
  case appGroupIDMissing
  case appGroupContainerUnavailable(String)
  case applicationNotFound

  public var errorDescription: String? {
    switch self {
    case .urlSchemeMissing:
      return "URL scheme not found for ShareLauncher"
    case .invalidURLScheme:
      return "Failed to create PodHaven URL scheme"
    case .noInputItems:
      return "No input items found in extension context"
    case .noURLFound:
      return "No URL found in shared content"
    case .urlLoadingFailed(let error):
      return "Failed to load URL: \(error)"
    case .itemNotURL:
      return "Shared item is not a URL"
    case .fileSizeUnavailable:
      return "Could not determine the shared file's size"
    case .fileTooLarge(let fileSize):
      return "Shared file is too large: \(fileSize) bytes"
    case .appGroupIDMissing:
      return "App group ID not found for ShareLauncher"
    case .appGroupContainerUnavailable(let appGroupID):
      return "App group container not found for \(appGroupID)"
    case .applicationNotFound:
      return "UIApplication not found in responder chain"
    }
  }
}
