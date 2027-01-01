// Copyright Justin Bishop, 2025

import Foundation

extension Data {
  static func random(size: Int = 1024) -> Data {
    var data = Data(count: size)
    unsafe data.withUnsafeMutableBytes { bytes in
      unsafe arc4random_buf(bytes.baseAddress, size)
    }
    return data
  }
}
