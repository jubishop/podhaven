// Copyright Justin Bishop, 2025

public import Foundation
public import Observation
import Tagged

@Observable @MainActor public class OPMLOutline: Hashable, Identifiable {
  public enum Status {
    case failed, waiting, downloading, finished
  }

  public let id = UUID()
  public internal(set) var status: Status
  package internal(set) var feedURL: FeedURL
  public internal(set) var text: String

  package init(status: Status, feedURL: FeedURL, text: String) {
    self.status = status
    self.feedURL = feedURL
    self.text = text
  }

  nonisolated public static func == (lhs: OPMLOutline, rhs: OPMLOutline) -> Bool {
    lhs.id == rhs.id
  }

  nonisolated public func hash(into hasher: inout Hasher) {
    hasher.combine(id)
  }
}
