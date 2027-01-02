// Copyright Justin Bishop, 2025

extension Int {
  public func zeroPadded(to length: Int) -> String {
    let str = String(self)
    let paddingNeeded = length - str.count
    guard paddingNeeded > 0 else { return str }
    return String(repeating: "0", count: paddingNeeded) + str
  }
}
