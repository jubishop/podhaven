import Foundation

// What Sentry keeps on the device. The files are its own, so an update can move them, which the tests
// would show.
struct SentryFiles {
  private let folder: URL

  init(cacheDirectoryPath: String) {
    folder = URL(filePath: cacheDirectoryPath, directoryHint: .isDirectory)
  }

  // Deletes each report that waits to be sent, and what Sentry gathered for the next one, that it
  // stored before a time, but not the feedback that waits with them. The random ID Sentry keeps for
  // the install stays, since the SDK remembers it, and Installation reads its file to keep the ID out
  // of reports.
  func deleteReports(before end: Date) throws {
    try remove(folder.appending(path: "SentryCrash"), before: end)
    for project in try contents(of: folder.appending(path: "io.sentry")) {
      // Each DSN has a folder. A file beside them has the next launch start with the profiler on.
      guard project.hasDirectoryPath else {
        try remove(project, before: end)
        continue
      }
      for item in try contents(of: project) {
        if item.lastPathComponent == "envelopes" {
          for envelope in try contents(of: item) where Self.isStored(envelope, before: end) {
            try keepFeedback(in: envelope)
          }
        } else {
          try remove(item, before: end)
        }
      }
    }
  }

  private func contents(of directory: URL) throws -> [URL] {
    do {
      return try FileManager.default.contentsOfDirectory(
        at: directory,
        includingPropertiesForKeys: [.isDirectoryKey]
      )
    } catch CocoaError.fileReadNoSuchFile {
      return []
    }
  }

  // An item whose date can't be read counts as old.
  private static func isStored(_ item: URL, before end: Date) -> Bool {
    let stored = try? item.resourceValues(forKeys: [.creationDateKey]).creationDate
    return stored ?? .distantPast < end
  }

  private func remove(_ item: URL, before end: Date = .distantFuture) throws {
    guard Self.isStored(item, before: end) else { return }
    do {
      try FileManager.default.removeItem(at: item)
    } catch CocoaError.fileNoSuchFile {}
  }

  private func keepFeedback(in file: URL) throws {
    let envelope: Data
    do {
      envelope = try Data(contentsOf: file)
    } catch CocoaError.fileReadNoSuchFile {
      // Sentry can still be deleting one it sent just before it closed.
      return
    }
    guard let feedback = SentryEnvelope.feedback(in: envelope) else { return try remove(file) }
    if feedback != envelope { try feedback.write(to: file, options: .atomic) }
  }
}
