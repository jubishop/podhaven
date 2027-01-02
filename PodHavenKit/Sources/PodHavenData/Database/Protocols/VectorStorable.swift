// Copyright Justin Bishop, 2026

public import Foundation
import PodHavenKit

public protocol VectorStorable {
  var vector: Data { get }
  var dimension: Int { get }
}

extension VectorStorable {
  // Allocates a new [Float]. Prefer `withFloatBuffer` in hot paths.
  public var floatVector: [Float] {
    unsafe withFloatBuffer { unsafe Array($0) }
  }

  // Zero-alloc view of the BLOB as a Float buffer. The pointer is only
  // valid inside `body` — never let it escape.
  public func withFloatBuffer<R>(
    _ body: (UnsafeBufferPointer<Float>) throws -> R
  ) rethrows -> R {
    let floatStride = MemoryLayout<Float>.size
    let expected = dimension * floatStride
    guard vector.count == expected else {
      Assert.fatal(
        "vector blob length \(vector.count) does not match dimension \(dimension) * \(floatStride)"
      )
    }
    return try unsafe vector.withUnsafeBytes { bytes in
      let buffer = unsafe bytes.bindMemory(to: Float.self)
      return try unsafe body(buffer)
    }
  }

  public static func vectorData(from floats: [Float]) -> Data {
    floats.withUnsafeBytes { unsafe Data($0) }
  }
}
