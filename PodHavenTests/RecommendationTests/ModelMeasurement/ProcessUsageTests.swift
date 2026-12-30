// Copyright Justin Bishop, 2026

import Foundation
import Testing

@testable import PodHaven

@Suite("of ProcessUsage")
struct ProcessUsageTests {
  @Test("a sample reads this process's CPU time, energy, and memory")
  func samplesThisProcess() {
    let before = ProcessUsage.sample()
    var checksum: UInt64 = 0
    for value in 0..<2_000_000 as Range<UInt64> { checksum = checksum &* 31 &+ value }
    let after = ProcessUsage.sample()

    #expect(checksum != 0)
    #expect(before.cpuSeconds > 0)
    #expect(after.cpuSeconds > before.cpuSeconds)
    #expect(after.energyJoules >= before.energyJoules)
    #expect(after.megabytes > 1)
    #expect(after.peakMegabytes >= before.megabytes)
  }

  @Test("a load costs what the process used while it ran")
  func loadCost() {
    let cost = ModelLoadCost(
      duration: .milliseconds(1_500),
      from: ProcessUsage(cpuSeconds: 2, energyJoules: 0, megabytes: 100, peakMegabytes: 120),
      to: ProcessUsage(cpuSeconds: 2.5, energyJoules: 0, megabytes: 116, peakMegabytes: 130)
    )

    #expect(cost.seconds == 1.5)
    #expect(cost.cpuSeconds == 0.5)
    #expect(cost.megabytes == 16)
  }
}
