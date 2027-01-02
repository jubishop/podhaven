// Copyright Justin Bishop, 2026

import Darwin
public import FactoryKit
import Foundation
import PodHavenKit

extension Container {
  public var processUsage: Factory<@Sendable () -> ProcessUsage> {
    Factory(self) { ProcessUsage.sample }.scope(.cached)
  }
}

// What the process has used since it started, and the memory it holds now. A value the system won't give is NaN.
public struct ProcessUsage: Sendable {
  public var cpuSeconds: Double
  // The processor's own energy, without the GPU's or Neural Engine's.
  public var energyJoules: Double
  // The memory iOS counts against the app's limit, which leaves out unchanged pages of a mapped file.
  public var megabytes: Double
  public var peakMegabytes: Double

  public init(cpuSeconds: Double, energyJoules: Double, megabytes: Double, peakMegabytes: Double) {
    self.cpuSeconds = cpuSeconds
    self.energyJoules = energyJoules
    self.megabytes = megabytes
    self.peakMegabytes = peakMegabytes
  }

  package static func sample() -> ProcessUsage {
    let memory = taskInfo(task_vm_info_data_t(), flavor: TASK_VM_INFO)
    return ProcessUsage(
      cpuSeconds: Double(clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)) / 1e9,
      energyJoules: energyJoules,
      megabytes: Double(memory?.phys_footprint) / 1e6,
      peakMegabytes: Double(memory?.ledger_phys_footprint_peak) / 1e6
    )
  }

  private static var energyJoules: Double {
    // Intel processors, which Simulator builds include, don't report it.
    #if arch(arm64)
    let power = taskInfo(task_power_info_v2_data_t(), flavor: TASK_POWER_INFO_V2)
    return Double(power?.task_energy) / 1e9
    #else
    return .nan
    #endif
  }

  private static func taskInfo<Info: BitwiseCopyable>(_ empty: Info, flavor: Int32) -> Info? {
    var info = empty
    var count = mach_msg_type_number_t(MemoryLayout<Info>.size / MemoryLayout<integer_t>.size)
    let result = withUnsafeMutableBytes(of: &info) { bytes in
      unsafe task_info(
        mach_task_self_,
        task_flavor_t(flavor),
        bytes.baseAddress?.assumingMemoryBound(to: integer_t.self),
        &count
      )
    }
    return result == KERN_SUCCESS ? info : nil
  }
}

extension Double {
  fileprivate init(_ value: (some BinaryInteger)?) {
    if let value { self = Double(value) } else { self = .nan }
  }
}

// What loading a model took.
public struct ModelLoadCost: Sendable {
  public let seconds: Double
  public let cpuSeconds: Double
  public let megabytes: Double

  public init(duration: Duration, from before: ProcessUsage, to after: ProcessUsage) {
    seconds = duration.asTimeInterval
    cpuSeconds = after.cpuSeconds - before.cpuSeconds
    megabytes = after.megabytes - before.megabytes
  }
}
