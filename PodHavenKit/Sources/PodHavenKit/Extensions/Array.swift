// Copyright Justin Bishop, 2025

import Foundation

extension Array {
  @inlinable public subscript(safe index: Int) -> Element? {
    indices.contains(index) ? self[index] : nil
  }
}

extension Array where Element: Identifiable {
  // For binding a row to its element. Rows from `ForEach($array)` bind by position, so a text field
  // that ends editing after its element is removed traps. This finds the element by ID instead, and
  // once it is gone, reads return the element given and writes do nothing.
  @inlinable public subscript(matching element: Element) -> Element {
    get { first { $0.id == element.id } ?? element }
    set {
      guard let index = firstIndex(where: { $0.id == element.id }) else { return }
      self[index] = newValue
    }
  }
}
