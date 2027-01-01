// Copyright Justin Bishop, 2026

public import FactoryKit
import Foundation

extension Container {
  public var dateProvider: Factory<any DateProviding> {
    Factory(self) { DateProvider() }.cached
  }
}

private struct DateProvider: DateProviding {
  var now: Date { Date() }
}
