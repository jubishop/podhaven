// Copyright Justin Bishop, 2025

public import Foundation

extension Data {
  public static func random(size: Int = 1024) -> Data {
    var data = Data(count: size)
    unsafe data.withUnsafeMutableBytes { bytes in
      unsafe arc4random_buf(bytes.baseAddress, size)
    }
    return data
  }
}
