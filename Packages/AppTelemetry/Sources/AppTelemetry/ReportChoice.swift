import Foundation

/// What someone chose about the reports an app sends by itself: crashes, hangs, errors, logs,
/// metrics, and traces. Feedback goes either way, since someone sends each message. The app stores the
/// choice and passes it at each launch.
public enum ReportChoice: Codable, Sendable, Equatable {
  /// Reports go. `since` is when someone last turned them back on, or nil if no one has turned them
  /// off. iOS can hand over its report of an earlier run days later, so none from before then goes.
  case on(since: Date?)
  /// Only feedback goes.
  case off

  // A launch deletes the reports that earlier runs stored before this time. Turning reports on again
  // deletes them too, but might not have been able to.
  var deletesReportsBefore: Date? {
    switch self {
    case .off: .distantFuture
    case .on(let since): since
    }
  }

  // Whether a report of this time may go.
  func sends(from time: Date?) -> Bool {
    switch self {
    case .off: false
    case .on(let since): since ?? .distantPast <= time ?? .distantFuture
    }
  }
}
