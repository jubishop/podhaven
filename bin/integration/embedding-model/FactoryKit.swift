// The part of FactoryKit that BGESmall.swift uses, so the probe builds without the app's packages.
public final class Container: Sendable {
  public static let shared = Container()
}

public enum Scope { case cached }

public struct Factory<Value> {
  private let make: () -> Value

  public init(_ container: Container, _ make: @escaping () -> Value) { self.make = make }
  public func scope(_ scope: Scope) -> Self { self }
  public func callAsFunction() -> Value { make() }
}
