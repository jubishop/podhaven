// Copyright Justin Bishop, 2025

public import Foundation
public import Observation
public import OrderedCollections

@Observable @MainActor public class OPMLFile: Identifiable {
  public enum Phase {
    case reviewing, importing
  }

  public let id = UUID()
  public let title: String
  public let skippedCount: Int
  public internal(set) var phase: Phase = .reviewing
  public var totalCount: Int {
    failed.count
      + waiting.count
      + downloading.count
      + finished.count
  }
  public var inProgressCount: Int {
    waiting.count + downloading.count
  }
  public package(set) var failed: OrderedSet<OPMLOutline> = []
  public package(set) var waiting: OrderedSet<OPMLOutline> = []
  public internal(set) var downloading: OrderedSet<OPMLOutline> = []
  public package(set) var finished: OrderedSet<OPMLOutline> = []

  package init(title: String, skippedCount: Int) {
    self.title = title
    self.skippedCount = skippedCount
  }
}
