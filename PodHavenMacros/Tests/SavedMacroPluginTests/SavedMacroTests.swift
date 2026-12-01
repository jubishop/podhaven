// Copyright Justin Bishop, 2025

import SwiftSyntaxMacrosTestSupport
import XCTest

@testable import SavedMacroPlugin

final class SavedMacroTests: XCTestCase {
  func testSavedMacroExpansion() {
    assertMacroExpansion(
      """
      import Tagged

      @Saved<UnsavedTest>
      struct Test {}

      struct UnsavedTest {}
      """,
      expandedSource: """
        import Tagged
        struct Test {

          typealias ID = Tagged<Self, Int64>

          let id: ID

          let creationDate: Date

          var unsaved: UnsavedTest



          init(id: ID, creationDate: Date, from unsaved: UnsavedTest) {
            self.id = id
            self.creationDate = creationDate
            self.unsaved = unsaved
          }
        }

        struct UnsavedTest {}
        """,
      macros: ["Saved": SavedMacro.self],
      indentationWidth: .spaces(2)
    )
  }

  func testSavedMacroWithoutGenericParameterReportsError() {
    assertMacroExpansion(
      """
      @Saved
      struct Test {}
      """,
      expandedSource: """
        struct Test {}
        """,
      diagnostics: [
        DiagnosticSpec(
          message: "@Saved requires a generic parameter specifying the unsaved type",
          line: 1,
          column: 1
        )
      ],
      macros: ["Saved": SavedMacro.self],
      indentationWidth: .spaces(2)
    )
  }
}
