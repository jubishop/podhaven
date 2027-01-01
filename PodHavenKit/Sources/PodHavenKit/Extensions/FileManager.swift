// Copyright Justin Bishop, 2025

public import FactoryKit
public import Foundation

extension Container {
  public var fileManager: Factory<any FileManaging> {
    Factory(self) { FileManager.default }
  }
}

extension FileManager: FileManaging {}
