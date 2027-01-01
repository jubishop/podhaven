// Copyright Justin Bishop, 2025

import SwiftSyntax
import SwiftSyntaxMacroExpansion
import SwiftSyntaxMacrosGenericTestSupport
import Testing

@testable import SavedMacroPlugin

@Suite("of Saved macro tests")
struct SavedMacroTests {
  @Test("the macro adds the ID, creation date, unsaved value, and initializer")
  func expansion() {
    expectExpansion(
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
        """
    )
  }

  @Test("the macro without a generic parameter reports an error")
  func missingGenericParameter() {
    expectExpansion(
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
      ]
    )
  }

  private func expectExpansion(
    _ source: String,
    expandedSource: String,
    diagnostics: [DiagnosticSpec] = [],
    sourceLocation: Testing.SourceLocation = #_sourceLocation
  ) {
    assertMacroExpansion(
      source,
      expandedSource: expandedSource,
      diagnostics: diagnostics,
      macroSpecs: ["Saved": MacroSpec(type: SavedMacro.self)],
      indentationWidth: .spaces(2),
      failureHandler: { failure in
        Issue.record(Comment(rawValue: failure.message), sourceLocation: sourceLocation)
      }
    )
  }
}
