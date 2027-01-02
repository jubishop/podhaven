// Copyright Justin Bishop, 2026

package import Foundation
import PodHavenKit

public enum SiriRequestOutcome: String, Codable, Sendable {
  case played
  case queued
  case needsName
  case noMatch
  case ambiguous
  case unsupported
  case unauthorized
  // The matched media was deleted or changed before it could play.
  case missing
  case noUnplayedEpisode
  // Nothing was current or in Up Next, or nothing followed the episode it finished.
  case nothingToPlay
  // It finished the current episode, then stopped there as someone had asked.
  case stoppedAfterEpisode
  case unavailable
  case superseded
  case timedOut
  case failed
  // Siri never asked to play what matched.
  case abandoned
  // The process ended before the request did.
  case interrupted
  // The extension handed the request to the app, which never received it.
  case handoffLost
}

// One Siri request, with nothing that names what was asked for or played.
public struct SiriRequestRecord: Codable, Equatable, Sendable {
  // How the request arrived, and for SiriKit, which process resolved it.
  enum Route: String, Codable, Sendable {
    case sirikitExtension
    case sirikitApp
    // Reached the app to play with no resolution found in either process.
    case sirikitUnknown
    // Siri's audio search and playback actions.
    case appIntents
    // A fixed phrase, or its action run some other way, such as from Shortcuts.
    case appShortcut
  }

  public enum QueueLocation: String, Codable, Sendable {
    case now
    case next
    case last
  }

  enum OtherRoute: String, Codable, Sendable {
    case none
    case sirikitExtension
    case sirikitApp
    case appIntents
    case appShortcut
  }

  var route: Route
  var startedAt: Date
  var build = AppInfo.buildNumber
  var outcome: SiriRequestOutcome?
  var matches: Int?
  var queue = QueueLocation.now
  var launchedApp: Bool?
  var launchToPlayMs: Int?
  var durationMs: Int?
  var appState: String?
  var protectedData: Bool?
  var carPlay: Bool?
  var otherRoute: OtherRoute?
  var deferred = false

  package var summary: String {
    func text(_ value: (some CustomStringConvertible)?) -> String {
      if let value { return value.description }
      return "unknown"
    }
    return """
      siriRequest route=\(route.rawValue) outcome=\(text(outcome?.rawValue)) \
      matches=\(text(matches)) queue=\(queue.rawValue) launchedApp=\(text(launchedApp)) \
      launchToPlayMs=\(text(launchToPlayMs)) durationMs=\(text(durationMs)) \
      appState=\(text(appState)) protectedData=\(text(protectedData)) \
      carPlay=\(text(carPlay)) otherRoute=\(text(otherRoute?.rawValue)) \
      deferred=\(deferred) build=\(build.prefix(16)) \
      startedAt=\(startedAt.ISO8601Format(.init(includingFractionalSeconds: true)))
      """
  }
}

extension SiriResolutionOperation.Summary {
  // Siri may follow a request this long after its last operation, such as once someone chooses
  // between matches.
  static let followUpWindow: TimeInterval = 60

  var endedAt: Date { startedAt.addingTimeInterval(totalMs / 1_000) }

  var asksForName: Bool { mode == "resolve" && outcome == "needsName" }

  // Whether Siri was left with something to ask or play.
  var expectsFollowUp: Bool {
    switch mode {
    case "resolve": ["unique", "ambiguous", "needsName"].contains(outcome)
    case "confirm": outcome == "unique"
    default: false
    }
  }

  // Resolving a name starts a new request, unless Siri was asking for the name.
  func follows(askedForName: Bool, endedAt: Date) -> Bool {
    guard startedAt.timeIntervalSince(endedAt) <= Self.followUpWindow else { return false }
    return mode != "resolve" || requestMode != "name" || askedForName
  }
}

// One request in the extension's journal, which holds its resolution, confirmation, and handover
// as separate operations.
struct SiriExtensionRequest: Sendable {
  // Its last operation's, which outlives its earlier ones in the bounded journal.
  let id: UUID
  let startedAt: Date
  let endedAt: Date
  let matches: Int?
  let build: String
  let handedOver: Bool
  // What to report unless Siri or the app takes the request further.
  let outcome: SiriRequestOutcome
  private let ended: Bool

  func isSettled(at date: Date) -> Bool {
    ended
      || date.timeIntervalSince(endedAt) > SiriResolutionOperation.Summary.followUpWindow
  }

  // Whether the app could have received this request then.
  func led(to arrival: Date) -> Bool {
    !ended
      && (-1...SiriResolutionOperation.Summary.followUpWindow)
        .contains(arrival.timeIntervalSince(endedAt))
  }

  static func requests(in records: [SiriResolutionJournal.Record]) -> [SiriExtensionRequest] {
    var groups: [[SiriResolutionJournal.Record]] = []
    for record in records {
      if let previous = groups.last?.last, previous.sessionID == record.sessionID,
        previous.summary.expectsFollowUp,
        record.summary.follows(
          askedForName: previous.summary.asksForName,
          endedAt: previous.summary.endedAt
        )
      {
        groups[groups.count - 1].append(record)
      } else {
        groups.append([record])
      }
    }
    return groups.compactMap(SiriExtensionRequest.init)
  }

  private init?(_ operations: [SiriResolutionJournal.Record]) {
    guard let first = operations.first, let last = operations.last else { return nil }
    let summary = last.summary
    id = summary.operationID
    startedAt = first.summary.startedAt
    endedAt = summary.endedAt
    matches = operations.lazy.compactMap(\.summary.matches).first
    build = last.build
    handedOver = summary.mode == "handle" && summary.outcome == "unique"
    if summary.phase != .finished {
      outcome = .interrupted
    } else if handedOver {
      outcome = .handoffLost
    } else if summary.expectsFollowUp, !summary.asksForName {
      outcome = .abandoned
    } else {
      outcome = SiriRequestOutcome(rawValue: summary.outcome) ?? .failed
    }
    ended = summary.phase == .finished && !handedOver && !summary.expectsFollowUp
  }
}
