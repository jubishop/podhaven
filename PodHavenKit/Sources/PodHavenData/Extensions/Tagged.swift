// Copyright Justin Bishop, 2025

public import Foundation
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

extension Tagged: DefaultsStorable where RawValue: Codable & Equatable {}

extension Tagged: Stringable where RawValue: Stringable {
  public var toString: String { rawValue.toString }
}

extension Tagged where RawValue == URL {
  public func convertToHTTPSURL() throws -> Self {
    Self(try rawValue.convertToHTTPSURL())
  }
}
