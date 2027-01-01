// Copyright Justin Bishop, 2026

import Accelerate
import Foundation

// Decone parameters for `NLContextualEmbedding` vectors. `mean` is the cone
// center; `principalComponents` are the next-most-dominant common directions,
// which empirically encode podcast *format* rather than topic.
public struct WhiteningTransform: Sendable {
  public static let principalComponentCount = 3

  public let mean: [Float]
  public let principalComponents: [[Float]]

  public init(mean: [Float], principalComponents: [[Float]]) {
    self.mean = mean
    self.principalComponents = principalComponents
  }

  // Center against `mean`, project out the first `k` PCs, re-normalize.
  // Zero-fills `destination` when the residual collapses (input lies in the
  // span of mean + top-k PCs) so cosine downstream lands at neutral.
  public func apply(
    _ vector: UnsafeBufferPointer<Float>,
    strippingTopK k: Int,
    into destination: UnsafeMutableBufferPointer<Float>
  ) {
    guard mean.count == vector.count, destination.count == mean.count else {
      unsafe destination.update(repeating: 0)
      return
    }
    mean.withUnsafeBufferPointer { meanPtr in
      unsafe VectorMath.subtract(vector, meanPtr, into: destination)
    }
    let stripCount = min(max(k, 0), principalComponents.count)
    for component in principalComponents.prefix(stripCount)
    where component.count == vector.count {
      component.withUnsafeBufferPointer { componentPtr in
        let projection = unsafe VectorMath.dotProduct(
          UnsafeBufferPointer(destination),
          componentPtr
        )
        unsafe VectorMath.scaledAddInPlace(componentPtr, scalar: -projection, into: destination)
      }
    }
    let norm = unsafe VectorMath.normalizeInPlace(destination)
    if norm == 0 { unsafe destination.update(repeating: 0) }
  }
}
