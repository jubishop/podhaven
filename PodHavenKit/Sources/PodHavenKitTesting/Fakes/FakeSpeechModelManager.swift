// Copyright Justin Bishop, 2026

public import Foundation
public import PodHavenData
public import PodHavenKit

public struct FakeSpeechModelManager: SpeechModelManaging {
  public let installRequests = ThreadSafe<[String]>([])

  private let supportedIdentifiers: Set<String>
  private let installedIdentifiers: Set<String>

  public init(
    supportedIdentifiers: Set<String> = ["en-US"],
    installedIdentifiers: Set<String> = ["en-US"]
  ) {
    self.supportedIdentifiers = supportedIdentifiers
    self.installedIdentifiers = installedIdentifiers
  }

  public func supportedLocaleIdentifiers() async -> Set<String> { supportedIdentifiers }
  public func installedLocaleIdentifiers() async -> Set<String> { installedIdentifiers }
  public func installModel(for locale: Locale) async throws {
    installRequests { $0.append(locale.identifier(.bcp47)) }
  }
}
