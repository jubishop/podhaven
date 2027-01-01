// Copyright Justin Bishop, 2026

import Foundation
import PodHavenKit
import PodHavenKitTesting
import Testing

@Suite("of FileManaging tests", .container)
struct FileManagingTests {
  enum WriteMethod: CaseIterable, Sendable {
    case asynchronous
    case synchronous
  }

  private let fileManager: any FileManaging = FileManager.default

  @Test(
    "the system file manager replaces a file without changing what an open reader sees",
    arguments: WriteMethod.allCases
  )
  func systemFileManagerReplacesFileAtomically(_ method: WriteMethod) async throws {
    let url = TestFiles.uniqueURL()
    let original = Data(repeating: 1, count: 4096)
    try await write(original, to: url, using: method)
    let reader = try FileHandle(forReadingFrom: url)

    let replacement = Data(repeating: 2, count: 16)
    try await write(replacement, to: url, using: method)

    #expect(try reader.readToEnd() == original)
    try reader.close()
    #expect(try await fileManager.readData(from: url) == replacement)
  }

  @Test("the system file manager tells a file it may not read from a missing or readable one")
  func systemFileManagerChecksReadAccess() throws {
    let url = TestFiles.uniqueURL()
    #expect { try fileManager.checkReadAccess(to: url) } throws: {
      ErrorKit.isMissingFile($0) && !ErrorKit.isPermissionDenied($0)
    }

    try fileManager.writeDataSynchronously(Data("library".utf8), to: url)
    #expect(throws: Never.self) { try fileManager.checkReadAccess(to: url) }

    try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: url.path)
    #expect { try fileManager.checkReadAccess(to: url) } throws: {
      ErrorKit.isPermissionDenied($0) && !ErrorKit.isMissingFile($0)
    }
  }

  @Test("the system file manager dates a copied file from its copy, not from its source")
  func systemFileManagerDatesCopyFromArrival() throws {
    let source = TestFiles.uniqueURL()
    try fileManager.writeDataSynchronously(Data("source".utf8), to: source)
    let sourceDate = Date().addingTimeInterval(-.days(400))
    try FileManager.default.setAttributes(
      [.creationDate: sourceDate, .modificationDate: sourceDate],
      ofItemAtPath: source.path
    )
    let copy = TestFiles.uniqueURL()

    try FileManager.default.copyItem(at: source, to: copy)

    #expect(try fileManager.addedToDirectoryDate(for: copy).approximatelyEquals(Date()))
  }

  @Test("the system file manager dates a moved file from its move, not from its source")
  func systemFileManagerDatesMoveFromArrival() throws {
    let source = TestFiles.uniqueURL()
    try fileManager.writeDataSynchronously(Data("source".utf8), to: source)
    let sourceDate = Date().addingTimeInterval(-.days(400))
    try FileManager.default.setAttributes(
      [.creationDate: sourceDate, .modificationDate: sourceDate],
      ofItemAtPath: source.path
    )
    let directory = TestFiles.uniqueURL()
    try fileManager.createDirectory(at: directory)
    let destination = directory.appendingPathComponent("moved")

    try fileManager.moveItem(at: source, to: destination)

    let modificationDate = try #require(
      try destination.resourceValues(forKeys: [.contentModificationDateKey])
        .contentModificationDate
    )
    #expect(modificationDate.approximatelyEquals(sourceDate))
    #expect(try fileManager.addedToDirectoryDate(for: destination).approximatelyEquals(Date()))
  }

  enum Implementation: CaseIterable, Sendable {
    case system
    case fake

    var fileManager: any FileManaging {
      switch self {
      case .system: FileManager.default
      case .fake: FakeFileManager()
      }
    }
  }

  @Test(
    "a move fails without replacing an existing destination or finding a missing source",
    arguments: Implementation.allCases
  )
  func failedMoves(_ implementation: Implementation) throws {
    let fileManager = implementation.fileManager
    let directory = TestFiles.uniqueURL()
    try fileManager.createDirectory(at: directory)
    let source = directory.appendingPathComponent("source")
    let destination = directory.appendingPathComponent("destination")
    let missing = directory.appendingPathComponent("missing")
    try fileManager.writeDataSynchronously(Data("source".utf8), to: source)
    try fileManager.writeDataSynchronously(Data("destination".utf8), to: destination)

    #expect {
      try fileManager.moveItem(at: source, to: destination)
    } throws: {
      ($0 as? CocoaError)?.code == .fileWriteFileExists
    }
    #expect {
      try fileManager.moveItem(at: missing, to: directory.appendingPathComponent("moved"))
    } throws: {
      ($0 as? CocoaError)?.code == .fileNoSuchFile && ErrorKit.isMissingFile($0)
    }
    #expect(try fileManager.readDataSynchronously(from: destination) == Data("destination".utf8))
    #expect(try fileManager.readDataSynchronously(from: source) == Data("source".utf8))
  }

  @Test(
    "a directory exists, and listing a missing one fails as missing",
    arguments: Implementation.allCases
  )
  func directoryExistenceAndMissingListing(_ implementation: Implementation) throws {
    let fileManager = implementation.fileManager
    let directory = TestFiles.uniqueURL()
    try fileManager.createDirectory(at: directory)

    #expect(fileManager.fileExists(at: directory))
    #expect(try fileManager.contentsOfDirectory(at: directory).isEmpty)
    #expect {
      try fileManager.contentsOfDirectory(at: directory.appendingPathComponent("missing"))
    } throws: {
      ($0 as? CocoaError)?.code == .fileReadNoSuchFile && ErrorKit.isMissingFile($0)
    }
  }

  @Test(
    "listing or removing a directory leaves a sibling whose name extends it alone",
    arguments: Implementation.allCases
  )
  func siblingWithLongerName(_ implementation: Implementation) throws {
    let fileManager = implementation.fileManager
    let root = TestFiles.uniqueURL()
    let directory = root.appendingPathComponent("dir")
    let sibling = root.appendingPathComponent("dir2")
    try fileManager.createDirectory(at: directory)
    try fileManager.createDirectory(at: sibling)
    let file = directory.appendingPathComponent("file")
    let siblingFile = sibling.appendingPathComponent("file")
    try fileManager.writeDataSynchronously(Data("file".utf8), to: file)
    try fileManager.writeDataSynchronously(Data("sibling".utf8), to: siblingFile)

    #expect(try fileManager.contentsOfDirectory(at: directory).map(\.lastPathComponent) == ["file"])
    try fileManager.removeItem(at: directory)

    #expect(!fileManager.fileExists(at: directory))
    #expect(!fileManager.fileExists(at: file))
    #expect(try fileManager.readDataSynchronously(from: siblingFile) == Data("sibling".utf8))
    #expect(try fileManager.contentsOfDirectory(at: root).map(\.lastPathComponent) == ["dir2"])
  }

  private func write(_ data: Data, to url: URL, using method: WriteMethod) async throws {
    switch method {
    case .asynchronous:
      try await fileManager.writeData(data, to: url)
    case .synchronous:
      try fileManager.writeDataSynchronously(data, to: url)
    }
  }
}
