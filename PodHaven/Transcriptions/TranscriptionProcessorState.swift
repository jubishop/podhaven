// Copyright Justin Bishop, 2026

import Foundation
import PodHavenData

struct ActiveTranscription: Sendable {
  enum Interruption: Sendable {
    case none
    case pause
    case discard
    case requeue
    case deletion(AsyncLatch<Void>)
    case mediaServicesReset
    case publisherTranscript
    case replacementRequest
    case thermalPressure

    var isNone: Bool {
      if case .none = self { return true }
      return false
    }
  }

  let token: UUID
  let episodeID: Episode.ID
  let workMode: TranscriptionWorkMode
  let task: Task<Void, any Error>
  var interruption = Interruption.none
}

enum MediaServicesState: Sendable {
  case available
  case lost(AsyncLatch<Void>)
}

enum ForegroundState: Sendable {
  case active
  case background
}

// A stopped drain stays `.stopping` until it finishes, so it, rather than a start meanwhile,
// decides whether to restart.
enum ForegroundDrain: Sendable {
  case idle
  case running(Task<Void, Never>)
  case stopping(Task<Void, Never>)

  var task: Task<Void, Never>? {
    switch self {
    case .idle: nil
    case .running(let task), .stopping(let task): task
    }
  }

  var isStopping: Bool {
    if case .stopping = self { return true }
    return false
  }
}
