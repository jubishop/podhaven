// Copyright Justin Bishop, 2026

import Foundation

@testable import PodHaven

struct FakeDevice: DeviceIdentifying {
  let identifierForVendor: UUID?
}
