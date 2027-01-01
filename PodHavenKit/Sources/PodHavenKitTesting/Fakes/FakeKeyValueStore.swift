// Copyright Justin Bishop, 2026

public import FactoryKit
public import Foundation
public import PodHavenKit

extension Container {
  public var fakeStandardDefaults: Factory<FakeKeyValueStore> {
    Factory(self) { FakeKeyValueStore() }.scope(.cached)
  }

  public var fakeSharedDefaults: Factory<FakeKeyValueStore> {
    Factory(self) { FakeKeyValueStore() }.scope(.cached)
  }
}

public final class FakeKeyValueStore: KeyValueStore {
  private struct State {
    var data: [String: Data] = [:]
    var strings: [String: String] = [:]
  }

  private let state = ThreadSafe(State())

  public init() {}

  public var allKeys: [String] {
    let state = state()
    return Array(Set(state.data.keys).union(state.strings.keys))
  }

  public func data(forKey defaultName: String) -> Data? {
    state().data[defaultName]
  }

  public func string(forKey defaultName: String) -> String? {
    state().strings[defaultName]
  }

  public func set(_ value: Any?, forKey defaultName: String) {
    state { state in
      if let data = value as? Data {
        state.data[defaultName] = data
        state.strings.removeValue(forKey: defaultName)
      } else if let string = value as? String {
        state.strings[defaultName] = string
        state.data.removeValue(forKey: defaultName)
      } else {
        state.data.removeValue(forKey: defaultName)
        state.strings.removeValue(forKey: defaultName)
      }
    }
  }

  public func removeObject(forKey defaultName: String) {
    state { state in
      state.data.removeValue(forKey: defaultName)
      state.strings.removeValue(forKey: defaultName)
    }
  }
}
