// Copyright Justin Bishop, 2026

public import Foundation

public protocol KeyValueStore: Sendable {
  var allKeys: [String] { get }
  func data(forKey defaultName: String) -> Data?
  func string(forKey defaultName: String) -> String?
  func set(_ value: Any?, forKey defaultName: String)
  func removeObject(forKey defaultName: String)
}

extension UserDefaults: KeyValueStore {
  public var allKeys: [String] {
    Array(dictionaryRepresentation().keys)
  }
}
