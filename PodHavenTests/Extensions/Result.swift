// Copyright Justin Bishop, 2025

import Foundation

extension Result where Success: Equatable {
  func isSuccessfulWith(_ expectedData: Success) -> Bool {
    if case .success(let data) = self { return data == expectedData }
    return false
  }

  func isSuccessfulWith() -> Success? {
    if case .success(let data) = self { return data }
    return nil
  }
}
