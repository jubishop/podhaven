// Copyright Justin Bishop, 2026

public import Foundation
import UniformTypeIdentifiers

public enum SharedAttachment {
  // A file URL loaded as an object is rebuilt from its text, without the sandbox access to open
  // the file, so the file's own representation is copied when the provider offers one.
  public static func copyFile(from provider: NSItemProvider, to directory: URL) async throws -> URL
  {
    let fileType = provider.registeredTypeIdentifiers.first { identifier in
      UTType(identifier)?.conforms(to: .url) != true
    }
    guard let fileType else {
      return try copyFile(at: try await loadURL(from: provider), to: directory)
    }

    return try await withCheckedThrowingContinuation { continuation in
      _ = provider.loadFileRepresentation(forTypeIdentifier: fileType) { url, error in
        guard let url else {
          continuation.resume(throwing: loadingError(error))
          return
        }
        // The provider deletes its file when this handler returns.
        do {
          continuation.resume(returning: try copyFile(at: url, to: directory))
        } catch {
          continuation.resume(throwing: error)
        }
      }
    }
  }

  public static func loadURL(from provider: NSItemProvider) async throws -> URL {
    try await withCheckedThrowingContinuation { continuation in
      _ = provider.loadObject(ofClass: URL.self) { url, error in
        guard let url else {
          continuation.resume(throwing: loadingError(error))
          return
        }
        continuation.resume(returning: url)
      }
    }
  }

  private static func loadingError(_ error: (any Error)?) -> ShareExtensionError {
    if let error { .urlLoadingFailed(error) } else { .itemNotURL }
  }

  private static func copyFile(at sourceURL: URL, to directory: URL) throws -> URL {
    guard let fileSize = try sourceURL.resourceValues(forKeys: [.fileSizeKey]).fileSize
    else { throw ShareExtensionError.fileSizeUnavailable }
    guard fileSize <= ShareExtensionContract.opmlByteLimit
    else { throw ShareExtensionError.fileTooLarge(fileSize) }

    let filename = ShareExtensionContract.sharedFileName(pathExtension: sourceURL.pathExtension)
    let copyURL = directory.appendingPathComponent(filename)
    try FileManager.default.copyItem(at: sourceURL, to: copyURL)
    return copyURL
  }
}
