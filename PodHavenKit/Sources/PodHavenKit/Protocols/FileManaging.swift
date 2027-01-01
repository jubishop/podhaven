// Copyright Justin Bishop, 2025

public import Foundation

public protocol FileManaging {
  // MARK: - Directory Paths

  var temporaryDirectory: URL { get }
  func urls(
    for directory: FileManager.SearchPathDirectory,
    in domainMask: FileManager.SearchPathDomainMask
  ) -> [URL]

  // MARK: - Data Operations

  func writeData(_ data: Data, to url: URL) async throws
  func readData(from url: URL) async throws -> Data
  func writeDataSynchronously(_ data: Data, to url: URL) throws
  func readDataSynchronously(from url: URL) throws -> Data
  func checkReadAccess(to url: URL) throws

  // MARK: - File Management Operations

  func removeItem(at url: URL) throws
  func moveItem(at sourceURL: URL, to destinationURL: URL) throws
  func createDirectory(
    at url: URL,
    withIntermediateDirectories createIntermediates: Bool,
    attributes: [FileAttributeKey: Any]?
  ) throws
  func createDirectory(
    at url: URL,
    withIntermediateDirectories createIntermediates: Bool
  ) throws

  // MARK: - Container

  func containerURL(forSecurityApplicationGroupIdentifier groupIdentifier: String) -> URL?

  // MARK: - File Attribute Operations

  func fileExists(atPath path: String) -> Bool
  func fileExists(at url: URL) -> Bool
  func fileSize(for url: URL) throws -> Int64
  func addedToDirectoryDate(for url: URL) throws -> Date
  func contentsOfDirectory(
    at url: URL,
    includingPropertiesForKeys keys: [URLResourceKey]?,
    options mask: FileManager.DirectoryEnumerationOptions
  ) throws -> [URL]
  func contentsOfDirectory(at url: URL) throws -> [URL]

  // MARK: - Backup Exclusion

  func isExcludedFromBackup(_ url: URL) throws -> Bool
  func excludeFromBackup(_ url: URL) throws
}

// MARK: - FileManaging Default Implementations

extension FileManaging {
  public func writeDataSynchronously(_ data: Data, to url: URL) throws {
    try data.write(to: url, options: .atomic)
  }

  public func readDataSynchronously(from url: URL) throws -> Data {
    try Data(contentsOf: url)
  }

  // Opens the file, since a file iOS has locked still exists and has the right permissions.
  public func checkReadAccess(to url: URL) throws {
    try FileHandle(forReadingFrom: url).close()
  }

  public func writeData(_ data: Data, to url: URL) async throws {
    try await withCheckedThrowingContinuation { continuation in
      do {
        try data.write(to: url, options: .atomic)
        continuation.resume()
      } catch {
        continuation.resume(throwing: error)
      }
    }
  }

  public func readData(from url: URL) async throws -> Data {
    try await withCheckedThrowingContinuation { continuation in
      do {
        let data = try Data(contentsOf: url)
        continuation.resume(returning: data)
      } catch {
        continuation.resume(throwing: error)
      }
    }
  }

  public func createDirectory(
    at url: URL,
    withIntermediateDirectories createIntermediates: Bool = true
  ) throws {
    try createDirectory(
      at: url,
      withIntermediateDirectories: createIntermediates,
      attributes: nil
    )
  }

  public func fileExists(at url: URL) -> Bool {
    fileExists(atPath: url.path)
  }

  public func fileSize(for url: URL) throws -> Int64 {
    let resourceValues = try url.resourceValues(forKeys: [.fileSizeKey])
    return Int64(resourceValues.fileSize ?? 0)
  }

  public func addedToDirectoryDate(for url: URL) throws -> Date {
    let resourceValues = try url.resourceValues(forKeys: [.addedToDirectoryDateKey])
    guard let date = resourceValues.addedToDirectoryDate
    else { throw CocoaError(.fileReadUnknown, userInfo: [NSFilePathErrorKey: url.path]) }

    return date
  }

  public func contentsOfDirectory(at url: URL) throws -> [URL] {
    try contentsOfDirectory(
      at: url,
      includingPropertiesForKeys: [.fileSizeKey],
      options: .skipsHiddenFiles
    )
  }

  public func isExcludedFromBackup(_ url: URL) throws -> Bool {
    try url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true
  }

  public func excludeFromBackup(_ url: URL) throws {
    var resourceValues = URLResourceValues()
    resourceValues.isExcludedFromBackup = true
    var url = url
    try url.setResourceValues(resourceValues)
  }
}
