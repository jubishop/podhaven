import Foundation
import Synchronization

// What Sentry keeps in its cache folder that names the install: a random ID, and each session, which
// holds that ID. The files are Sentry's own, so an update can move them, which the tests would show.
final class Installation: Sendable {
  private let folder: URL
  private let id = Mutex<String?>(nil)

  init(cacheDirectoryPath: String) {
    folder = URL(filePath: cacheDirectoryPath, directoryHint: .isDirectory)
  }

  // Whether this is the installation ID, which Sentry gives as the user's wherever it finds none: in
  // logs and metrics, and in an event of an earlier run that names no user, such as a hang iOS
  // reports a day later, since the scope doesn't apply to it.
  func isID(_ userID: String) -> Bool {
    id.withLock { id in
      // Sentry writes the file before it first uses the ID.
      if id == nil {
        id = try? String(contentsOf: folder.appending(path: "INSTALLATION"), encoding: .utf8)
      }
      return id == userID
    }
  }

  // Deletes the session that a run with sessions on left open. Sentry would send it with the next
  // crash, however much later, even with sessions off. A watchdog termination that Sentry held back,
  // to add what MetricKit says of it, keeps its session inside. Each DSN has a folder of its own.
  func deleteSessions() {
    let files = FileManager.default
    let projects = try? files.contentsOfDirectory(
      at: folder.appending(path: "io.sentry"),
      includingPropertiesForKeys: nil
    )
    for project in projects ?? [] {
      for session in ["session.current", "session.crashed", "session.abnormal"] {
        try? files.removeItem(at: project.appending(path: session))
      }
      let held = project.appending(path: "held-fatal-report.json")
      if let data = try? Data(contentsOf: held),
        var report = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
        report.removeValue(forKey: "session") != nil,
        let rest = try? JSONSerialization.data(withJSONObject: report)
      {
        try? rest.write(to: held, options: .atomic)
      }
    }
  }
}
