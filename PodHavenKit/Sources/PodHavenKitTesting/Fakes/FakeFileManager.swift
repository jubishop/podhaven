// Copyright Justin Bishop, 2025

public import FactoryKit
public import Foundation
public import PodHavenKit

extension Container {
  public var fakeFileManager: Factory<FakeFileManager> {
    Factory(self) { FakeFileManager() }.scope(.cached)
  }
}

public final class FakeFileManager: FileManaging, Sendable {
  // MARK: - State

  private let inMemoryFiles = ThreadSafe<[URL: Data]>([:])
  private let addedDates = ThreadSafe<[URL: Date]>([:])
  private let movedItemDestinations = ThreadSafe<[URL: URL]>([:])
  // Paths, not URLs: a directory URL may or may not end in a slash.
  private let createdDirectoryPaths = ThreadSafe<Set<String>>([])
  private let backupExcludedPaths = ThreadSafe<Set<String>>([])
  private let removeItemActions = ThreadSafe<[URL: @Sendable () throws -> Void]>([:])
  private let removeItemCallCounts = ThreadSafe<[URL: Int]>([:])
  private let removeItemErrors = ThreadSafe<[URL: any Error & Sendable]>([:])
  private struct FileSizeErrorRule: Sendable {
    var successfulCallsRemaining: Int
    let error: any Error & Sendable
  }
  private let fileSizeErrorRules = ThreadSafe<[URL: FileSizeErrorRule]>([:])
  private let readAccessErrors = ThreadSafe<[URL: any Error & Sendable]>([:])
  private let writeErrors = ThreadSafe<[URL: any Error & Sendable]>([:])

  // MARK: - Initialization

  public init() {}

  // MARK: - Directory Paths

  public var temporaryDirectory: URL { URL(fileURLWithPath: "/tmp/fake") }

  private let directories = TestFiles.uniqueURL()

  // Episodes resolve their cached file paths on database queues, outside the
  // test's container, so every fake shares one application support directory.
  private static let applicationSupportDirectory = TestFiles.uniqueURL()

  public func urls(
    for directory: FileManager.SearchPathDirectory,
    in domainMask: FileManager.SearchPathDomainMask
  ) -> [URL] {
    guard directory != .applicationSupportDirectory
    else { return [Self.applicationSupportDirectory] }

    return [directories.appendingPathComponent(String(directory.rawValue))]
  }

  // MARK: - Data Operations

  public func writeData(_ data: Data, to url: URL) async throws {
    store(data, at: url)
  }

  public func readData(from url: URL) async throws -> Data {
    guard let data = inMemoryFiles[url]
    else { throw Self.cocoaError(.fileReadNoSuchFile, .ENOENT, at: url) }

    return data
  }

  public func writeDataSynchronously(_ data: Data, to url: URL) throws {
    if let error = writeErrors[url] { throw error }
    store(data, at: url)
  }

  public func readDataSynchronously(from url: URL) throws -> Data {
    guard let data = inMemoryFiles[url]
    else { throw Self.cocoaError(.fileReadNoSuchFile, .ENOENT, at: url) }

    return data
  }

  public func checkReadAccess(to url: URL) throws {
    if let error = readAccessErrors[url] { throw error }
    guard inMemoryFiles[url] != nil
    else { throw Self.cocoaError(.fileReadNoSuchFile, .ENOENT, at: url) }
  }

  // MARK: - File Management Operations

  public func removeItem(at url: URL) throws {
    removeItemCallCounts { $0[url, default: 0] += 1 }
    if let action = removeItemActions({ $0.removeValue(forKey: url) }) {
      try action()
    }
    if let error = removeItemErrors({ $0.removeValue(forKey: url) }) { throw error }
    guard fileExists(at: url) else { throw Self.cocoaError(.fileNoSuchFile, .ENOENT, at: url) }
    let removedPath = Self.itemPath(url)
    let isRemoved = { (path: String) in
      path == removedPath || Self.isDescendant(path, of: removedPath)
    }
    inMemoryFiles { files in
      files = files.filter { !isRemoved(Self.itemPath($0.key)) }
    }
    addedDates { dates in
      dates = dates.filter { !isRemoved(Self.itemPath($0.key)) }
    }
    createdDirectoryPaths { paths in
      paths = paths.filter { !isRemoved($0) }
    }
    backupExcludedPaths { paths in
      paths = paths.filter { !isRemoved($0) }
    }
  }

  public func moveItem(at sourceURL: URL, to destinationURL: URL) throws {
    guard !fileExists(at: destinationURL) else {
      throw Self.cocoaError(.fileWriteFileExists, .EEXIST, at: destinationURL)
    }
    guard let data = inMemoryFiles[sourceURL] else {
      throw Self.cocoaError(.fileNoSuchFile, .ENOENT, at: sourceURL)
    }

    inMemoryFiles { $0.removeValue(forKey: sourceURL) }
    addedDates { $0.removeValue(forKey: sourceURL) }
    store(data, at: destinationURL)
    movedItemDestinations[sourceURL] = destinationURL
    // A removal hook follows its file, as a file keeps its identity across a move.
    if let action = removeItemActions({ $0.removeValue(forKey: sourceURL) }) {
      removeItemActions { $0[destinationURL] = action }
    }
    let destinationPath = Self.itemPath(destinationURL)
    backupExcludedPaths { paths in
      if paths.remove(Self.itemPath(sourceURL)) != nil {
        paths.insert(destinationPath)
      } else {
        paths.remove(destinationPath)
      }
    }
  }

  public func createDirectory(
    at url: URL,
    withIntermediateDirectories createIntermediates: Bool,
    attributes: [FileAttributeKey: Any]?
  ) throws {
    createdDirectoryPaths { $0.insert(Self.itemPath(url)) }
  }

  // MARK: - File Attribute Operations

  public func fileExists(atPath path: String) -> Bool {
    let itemPath = Self.itemPath(URL(filePath: path))
    return inMemoryFiles().keys.contains { Self.itemPath($0) == itemPath }
      || directoryExists(atPath: itemPath)
  }

  public func contentsOfDirectory(
    at url: URL,
    includingPropertiesForKeys keys: [URLResourceKey]?,
    options mask: FileManager.DirectoryEnumerationOptions
  ) throws -> [URL] {
    let directoryPath = Self.itemPath(url)
    guard directoryExists(atPath: directoryPath) else {
      throw Self.cocoaError(.fileReadNoSuchFile, .ENOENT, at: url)
    }

    let files = inMemoryFiles().keys
      .filter { Self.itemPath($0.deletingLastPathComponent()) == directoryPath }
    let subdirectoryNames = Set(
      createdDirectoryPaths()
        .filter { Self.isDescendant($0, of: directoryPath) }
        .compactMap { $0.dropFirst(directoryPath.count + 1).split(separator: "/").first }
    )
    let subdirectories = subdirectoryNames.map {
      url.appending(path: String($0), directoryHint: .isDirectory)
    }
    return (files + subdirectories).sorted { $0.absoluteString < $1.absoluteString }
  }

  // MARK: - Backup Exclusion

  public func isExcludedFromBackup(_ url: URL) throws -> Bool {
    try requireItem(at: url)
    return backupExcludedPaths().contains(Self.itemPath(url))
  }

  public func excludeFromBackup(_ url: URL) throws {
    try requireItem(at: url)
    backupExcludedPaths { $0.insert(Self.itemPath(url)) }
  }

  private func requireItem(at url: URL) throws {
    guard fileExists(at: url) else { throw Self.cocoaError(.fileNoSuchFile, .ENOENT, at: url) }
  }

  // A written file's directory exists from then on, since a real write needs it.
  private func store(_ data: Data, at url: URL) {
    inMemoryFiles[url] = data
    addedDates[url] = Date()
    createdDirectoryPaths { $0.insert(Self.itemPath(url.deletingLastPathComponent())) }
  }

  // Creating a directory creates its ancestors too.
  private func directoryExists(atPath path: String) -> Bool {
    createdDirectoryPaths().contains { $0 == path || Self.isDescendant($0, of: path) }
  }

  private static func itemPath(_ url: URL) -> String {
    url.standardizedFileURL.path
  }

  private static func isDescendant(_ path: String, of ancestorPath: String) -> Bool {
    path.hasPrefix(ancestorPath + "/")
  }

  // Matches the real FileManager's error shapes.
  private static func cocoaError(
    _ code: CocoaError.Code,
    _ posixCode: POSIXErrorCode,
    at url: URL
  ) -> CocoaError {
    CocoaError(
      code,
      userInfo: [
        NSFilePathErrorKey: url.path,
        NSURLErrorKey: url,
        NSUnderlyingErrorKey: POSIXError(posixCode),
      ]
    )
  }

  public func containerURL(forSecurityApplicationGroupIdentifier groupIdentifier: String) -> URL? {
    directories.appendingPathComponent(groupIdentifier)
  }

  public func setFileSizeError(
    _ error: any Error & Sendable,
    for url: URL,
    afterSuccessfulCalls: Int = 0
  ) {
    fileSizeErrorRules {
      $0[url] = FileSizeErrorRule(successfulCallsRemaining: afterSuccessfulCalls, error: error)
    }
  }

  public func setReadAccessError(_ error: any Error & Sendable, for url: URL) {
    readAccessErrors { $0[url] = error }
  }

  public func setWriteError(_ error: any Error & Sendable, for url: URL) {
    writeErrors { $0[url] = error }
  }

  public func setRemoveItemError(_ error: any Error & Sendable, for url: URL) {
    removeItemErrors { $0[url] = error }
  }

  public func runBeforeRemovingItem(
    at url: URL,
    _ action: @escaping @Sendable () throws -> Void
  ) {
    removeItemActions { $0[url] = action }
  }

  public func removeItemCallCount(for url: URL) -> Int {
    removeItemCallCounts()[url, default: 0]
  }

  public func destination(ofMovedItem url: URL) -> URL? {
    movedItemDestinations[url]
  }

  public func setAddedToDirectoryDate(_ date: Date, for url: URL) {
    addedDates[url] = date
  }

  public func addedToDirectoryDate(for url: URL) throws -> Date {
    guard let date = addedDates[url]
    else { throw CocoaError(.fileReadNoSuchFile, userInfo: [NSFilePathErrorKey: url.path]) }

    return date
  }

  public func fileSize(for url: URL) throws -> Int64 {
    if let rule = fileSizeErrorRules()[url] {
      guard rule.successfulCallsRemaining > 0 else {
        fileSizeErrorRules { $0.removeValue(forKey: url) }
        throw rule.error
      }
      fileSizeErrorRules {
        $0[url] = FileSizeErrorRule(
          successfulCallsRemaining: rule.successfulCallsRemaining - 1,
          error: rule.error
        )
      }
    }

    guard let data = inMemoryFiles[url]
    else {
      throw NSError(
        domain: NSCocoaErrorDomain,
        code: CocoaError.fileReadNoSuchFile.rawValue,
        userInfo: [
          NSUnderlyingErrorKey: NSError(
            domain: NSPOSIXErrorDomain,
            code: Int(ENOENT),
            userInfo: [NSFilePathErrorKey: url.path]
          )
        ]
      )
    }

    return Int64(data.count)
  }
}
