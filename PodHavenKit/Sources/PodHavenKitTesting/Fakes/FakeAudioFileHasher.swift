// Copyright Justin Bishop, 2026

package import Foundation
public import PodHavenData

public struct FakeAudioFileHasher: AudioFileHashing {
  public static let defaultSHA256 =
    "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"

  private let result: String

  package init(result: String = Self.defaultSHA256) {
    self.result = result
  }

  package func sha256(of _: URL) throws -> String {
    result
  }
}
