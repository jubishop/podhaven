// Copyright Justin Bishop, 2027

import PodHavenData
import SwiftUI
import Testing

@testable import PodHaven

@Suite("of ListEditMode tests")
struct ListEditModeTests {
  @Test(
    "a list's edit mode and the one its view binds match both ways",
    arguments: [
      (.inactive, .inactive), (.transient, .transient), (.active, .active),
    ] as [(ListEditMode, EditMode)]
  )
  func matchesEnvironment(mode: ListEditMode, editMode: EditMode) {
    #expect(mode.environmentValue == editMode)
    #expect(mode.isEditing == editMode.isEditing)

    var bound: ListEditMode = mode == .inactive ? .active : .inactive
    bound.environmentValue = editMode
    #expect(bound == mode)
  }
}
