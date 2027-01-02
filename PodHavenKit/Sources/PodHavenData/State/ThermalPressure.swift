// Copyright Justin Bishop, 2026

public import Foundation

public enum ThermalPressure: String, Sendable {
  case nominal
  case fair
  case serious
  case critical
  case unknown

  public init(_ state: ProcessInfo.ThermalState) {
    self =
      switch state {
      case .nominal: .nominal
      case .fair: .fair
      case .serious: .serious
      case .critical: .critical
      @unknown default: .unknown
      }
  }

  public var permitsDiscretionaryWork: Bool {
    switch self {
    case .nominal, .fair: true
    case .serious, .critical, .unknown: false
    }
  }
}
