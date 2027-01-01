// Copyright Justin Bishop, 2025

import Foundation
public import GRDB
public import PodHavenKit
public import Tagged

extension Tagged: @retroactive SQLExpressible
where RawValue: SQLExpressible {}

extension Tagged: @retroactive StatementBinding
where RawValue: StatementBinding {}

extension Tagged: @retroactive StatementColumnConvertible
where RawValue: StatementColumnConvertible {}

extension Tagged: @retroactive DatabaseValueConvertible
where RawValue: DatabaseValueConvertible {}

extension Tagged: @retroactive DefaultsStorable where RawValue: Codable & Equatable {}

extension Tagged: Stringable where RawValue: Stringable {
  var toString: String { rawValue.toString }
}

extension Tagged where RawValue == URL {
  func convertToHTTPSURL() throws -> Self {
    Self(try rawValue.convertToHTTPSURL())
  }
}
