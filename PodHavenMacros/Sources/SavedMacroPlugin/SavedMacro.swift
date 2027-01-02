// Copyright Justin Bishop, 2025

import SwiftCompilerPlugin
import SwiftSyntax
import SwiftSyntaxBuilder
import SwiftSyntaxMacros

struct SavedMacro: MemberMacro {
  static func expansion(
    of node: AttributeSyntax,
    providingMembersOf declaration: some DeclGroupSyntax,
    conformingTo protocols: [TypeSyntax] = [],
    in context: some MacroExpansionContext
  ) throws -> [DeclSyntax] {
    // Extract the generic type parameter
    guard let identifierType = node.attributeName.as(IdentifierTypeSyntax.self),
      let genericClause = identifierType.genericArgumentClause,
      let firstArgument = genericClause.arguments.first?.argument
    else {
      throw MacroError.noGenericParameter
    }

    let unsavedType = firstArgument.trimmed.description
    let access = accessPrefix(of: declaration)

    return [
      DeclSyntax("// MARK: - Saved"),
      DeclSyntax(""),
      DeclSyntax("\(raw: access)typealias ID = Tagged<Self, Int64>"),
      DeclSyntax("\(raw: access)let id: ID"),
      DeclSyntax("\(raw: access)let creationDate: Date"),
      DeclSyntax("\(raw: access)var unsaved: \(raw: unsavedType)"),
      DeclSyntax(""),
      DeclSyntax(
        """
        \(raw: access)init(id: ID, creationDate: Date, from unsaved: \(raw: unsavedType)) {
          self.id = id
          self.creationDate = creationDate
          self.unsaved = unsaved
        }
        """
      ),
    ]
  }

  // Members are internal unless they say otherwise, so without this, other modules couldn't use
  // those of a public or package type.
  private static func accessPrefix(of declaration: some DeclGroupSyntax) -> String {
    for modifier in declaration.modifiers {
      switch modifier.name.tokenKind {
      case .keyword(.public): return "public "
      case .keyword(.package): return "package "
      default: continue
      }
    }
    return ""
  }
}

enum MacroError: Error, CustomStringConvertible {
  case noGenericParameter

  var description: String {
    switch self {
    case .noGenericParameter:
      return "@Saved requires a generic parameter specifying the unsaved type"
    }
  }
}

@main
struct SavedMacroPlugin: CompilerPlugin {
  let providingMacros: [any Macro.Type] = [
    SavedMacro.self
  ]
}
