// Copyright Justin Bishop, 2027

// SwiftUI's `EditMode`, which macOS lacks.
public enum ListEditMode: Sendable {
  case inactive
  case transient
  case active

  public var isEditing: Bool { self != .inactive }
}
