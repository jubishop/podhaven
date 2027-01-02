// Copyright Justin Bishop, 2025

import Foundation
public import PodHavenKit
import Testing

public protocol MethodCalling: Sendable {
  var callOrder: Int { get }
  var methodName: String { get }
  var toString: String { get }
}

public struct MethodCall<Parameters: Sendable>: MethodCalling {
  public let callOrder: Int
  public let methodName: String
  public let parameters: Parameters
  public var toString: String {
    "\(methodName)(\(parameters))"
  }
}

public protocol FakeCallable {
  var callOrder: ThreadSafe<Int> { get }
  var callsByType: ThreadSafe<[ObjectIdentifier: [any MethodCalling]]> { get }
}

extension FakeCallable {
  // MARK: - Call Tracking

  public func recordCall<Parameters: Sendable>(
    methodName: String,
    parameters: Parameters = ()
  ) {
    callOrder { $0 += 1 }
    let call = MethodCall(
      callOrder: callOrder(),
      methodName: methodName,
      parameters: parameters
    )
    let key = ObjectIdentifier(MethodCall<Parameters>.self)
    callsByType { $0[key, default: []].append(call) }
  }

  public func clearAllCalls() {
    callOrder(0)
    callsByType { $0.removeAll() }
  }

  public var allCallsInOrder: [any MethodCalling] {
    callsByType().values
      .flatMap { $0 }
      .sorted { $0.callOrder < $1.callOrder }
  }

  // MARK: - Call Filtering

  public func calls<T: MethodCalling>(of type: T.Type) -> [T] {
    let key = ObjectIdentifier(type)
    return (callsByType[key] as? [T]) ?? []
  }

  public func calls(methodName: String) -> [any MethodCalling] {
    callsByType().values.flatMap { $0 }.filter { $0.methodName == methodName }
  }

  // MARK: - Assertion Helpers

  public func expectCalls(methodName: String, count: Int = 1) throws -> [any MethodCalling] {
    let methodMatchingCalls = calls(methodName: methodName)
    guard methodMatchingCalls.count == count else {
      throw TestError.unexpectedCallCount(
        expected: count,
        actual: methodMatchingCalls.count,
        type: methodName
      )
    }
    return methodMatchingCalls
  }

  public func expectCall<Parameters: Sendable>(methodName: String, parameters: Parameters.Type)
    throws -> MethodCall<Parameters>
  {
    let call = try #require(try expectCalls(methodName: methodName).first)
    guard let typedCall = call as? MethodCall<Parameters> else {
      throw TestError.unexpectedCall(
        type: "MethodCall<\(String(describing: Parameters.self))>.\(methodName)",
        calls: [call.toString]
      )
    }
    return typedCall
  }

  public func expectNoCall(methodName: String) throws {
    let methodMatchingCalls = calls(methodName: methodName)
    guard methodMatchingCalls.isEmpty else {
      throw TestError.unexpectedCall(
        type: methodName,
        calls: methodMatchingCalls.map(\.toString)
      )
    }
  }
}
