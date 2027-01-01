// Copyright Justin Bishop, 2026

import Foundation
import PodHavenKit
import PodHavenKitTesting
import Testing
import UniformTypeIdentifiers

@Suite("of shared attachment tests")
struct SharedAttachmentTests {
  private static let contents = "<opml version=\"2.0\"/>"

  private func makeDirectory() throws -> URL {
    let directory = TestFiles.uniqueURL()
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
  }

  private func makeFile(_ data: Data = Data(Self.contents.utf8)) throws -> URL {
    let file = try makeDirectory().appendingPathComponent("feeds.opml")
    try data.write(to: file)
    return file
  }

  private func expectCopy(at url: URL, in directory: URL) throws {
    #expect(url.deletingLastPathComponent().path == directory.path)
    #expect(url.lastPathComponent.hasPrefix(ShareExtensionContract.sharedFilePrefix))
    #expect(try String(contentsOf: url, encoding: .utf8) == Self.contents)
  }

  @Test("a shared file is copied under a shared name that keeps its extension")
  func copiesFile() async throws {
    let provider = try #require(NSItemProvider(contentsOf: try makeFile()))
    let directory = try makeDirectory()

    let copy = try await SharedAttachment.copyFile(from: provider, to: directory)

    try expectCopy(at: copy, in: directory)
    #expect(copy.pathExtension == "opml")
  }

  @Test("a shared file is copied even when the extension can't open its original path")
  func copiesFileWithUnreadableOriginal() async throws {
    let file = try makeFile()
    let unreadable = TestFiles.uniqueURL().appendingPathExtension("opml")
    let provider = NSItemProvider(object: unreadable as NSURL)
    let fileType = try #require(UTType(filenameExtension: "opml"))
    provider.registerFileRepresentation(for: fileType) { completion in
      completion(file, false, nil)
      return nil
    }
    let directory = try makeDirectory()

    let copy = try await SharedAttachment.copyFile(from: provider, to: directory)

    try expectCopy(at: copy, in: directory)
  }

  @Test("a shared file offered only as a URL is copied from that URL")
  func copiesFileOfferedOnlyAsURL() async throws {
    let provider = NSItemProvider(object: try makeFile() as NSURL)
    let directory = try makeDirectory()

    let copy = try await SharedAttachment.copyFile(from: provider, to: directory)

    try expectCopy(at: copy, in: directory)
    #expect(copy.pathExtension == "opml")
  }

  @Test("a shared file over the size limit is refused and leaves no copy")
  func refusesLargeFile() async throws {
    let size = ShareExtensionContract.opmlByteLimit + 1
    let provider = try #require(NSItemProvider(contentsOf: try makeFile(Data(count: size))))
    let directory = try makeDirectory()

    let error = await #expect(throws: ShareExtensionError.self) {
      try await SharedAttachment.copyFile(from: provider, to: directory)
    }

    guard case .fileTooLarge(size) = error else {
      Issue.record("Expected the file's size to be refused, got \(String(describing: error))")
      return
    }
    #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
  }

  @Test("a shared link loads unchanged")
  func loadsLink() async throws {
    let link = try #require(URL(string: "https://example.com/feed.xml?show=1&page=2"))

    let url = try await SharedAttachment.loadURL(from: NSItemProvider(object: link as NSURL))

    #expect(url == link)
  }

  @Test("an attachment without a URL fails to load")
  func refusesText() async throws {
    let provider = NSItemProvider(object: "not a link" as NSString)

    let error = await #expect(throws: ShareExtensionError.self) {
      try await SharedAttachment.loadURL(from: provider)
    }

    guard case .urlLoadingFailed = error else {
      Issue.record("Expected the load to fail, got \(String(describing: error))")
      return
    }
  }
}
