// Copyright Justin Bishop, 2025

import Tagged

// Generates a Saved model's members from its unsaved type, as in
// `@Saved<UnsavedYourType> struct YourType { ... }`.
@attached(
  member,
  names: named(ID),
  named(id),
  named(unsaved),
  named(creationDate),
  named(init(id:creationDate:from:))
)
public macro Saved<T>() = #externalMacro(module: "SavedMacroPlugin", type: "SavedMacro")
