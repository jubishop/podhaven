// Copyright Justin Bishop, 2026

package import FactoryKit
import Foundation
import MetricKit
import PodHavenKit
package import Sentry

extension Container {
  package var metricKitCrashCapture: Factory<@Sendable (Sentry.Event, [Sentry.Attachment]) -> Void>
  {
    Factory(self) {
      { event, attachments in
        SentrySDK.capture(event: event) { scope in
          for attachment in attachments {
            scope.addAttachment(attachment)
          }
        }
      }
    }
  }
}

extension DiagnosticReport.Environment {
  // MetricKit gives zero for a process it can't name.
  var processID: pid_t? {
    guard let pid, pid > 0 else { return nil }
    return pid
  }
}

enum MetricKitCrashTermination: String {
  case watchdog
  case memoryLimit = "memory_limit"
  case resourceLimit = "resource_limit"
  case guardViolation = "guard"
  case killed = "sigkill"

  // Sentry's in-process reporter catches the catchable fatal signals and the
  // Mach exceptions behind them, but never SIGKILL or the kernel's EXC_RESOURCE
  // and EXC_GUARD kills. Only those are eligible, so its reports aren't duplicated.
  init?(_ crash: CrashDiagnostic) {
    if crash.terminationCategory == .watchdog {
      self = .watchdog
    } else if crash.exceptionType == Int(EXC_RESOURCE) {
      self = .resourceLimit
    } else if crash.exceptionType == Int(EXC_GUARD) {
      self = .guardViolation
    } else if crash.signal == Int(SIGKILL) {
      self = .killed
    } else {
      return nil
    }
  }

  var title: String {
    switch self {
    case .watchdog: "Watchdog termination"
    case .memoryLimit: "Memory-limit termination"
    case .resourceLimit: "Resource-limit termination"
    case .guardViolation: "Guard termination"
    case .killed: "SIGKILL termination"
    }
  }
}

package struct MetricKitCrashReport {
  package static let maximumCapturesPerPeriod = 5
  package static let maximumAttachmentBytes = 256 * 1024
  package static let maximumThreads = 32
  package static let maximumFramesPerThread = 128
  package static let maximumReasonLength = 512

  private static let mechanism = "MXCrashDiagnostic"

  private enum ConversionError: Error {
    case noFrames
  }

  let event: Sentry.Event
  let attachments: [Sentry.Attachment]
  let frameCount: Int
  let attachmentStatus: String

  init(
    _ report: DiagnosticReport,
    json: Data,
    termination: MetricKitCrashTermination,
    tree: CallStackTree,
    crash: CrashDiagnostic?,
    launchTimeline: [String: Any]
  ) throws {
    let executable = Container.shared.mainBundle().infoDictionary?["CFBundleExecutable"] as? String
    var threads: [SentryThread] = []
    var images: [DebugMeta] = []
    var imageIDs: Set<UUID> = []
    var frameCount = 0
    var truncatedThreads = 0
    for (index, callStack) in tree.callStackThreads.enumerated()
    where index < Self.maximumThreads || callStack.threadAttributed == true {
      let path = Self.callerFirstPath(callStack.rootFrames)
      let kept = path.suffix(Self.maximumFramesPerThread)
      if kept.count < path.count { truncatedThreads += 1 }
      var frames: [Frame] = []
      for callStackFrame in kept {
        let binaryName = callStackFrame.binaryName(from: tree)
        let frame = Frame()
        frame.package = binaryName
        frame.inApp = NSNumber(value: binaryName == nil || binaryName == executable)
        if let address = callStackFrame.address {
          frame.instructionAddress = Self.hex(address)
          if let offset = callStackFrame.offsetIntoBinaryTextSegment, offset < address {
            let imageAddress = Self.hex(address - offset)
            frame.imageAddress = imageAddress
            if let uuid = callStackFrame.binaryUUID, imageIDs.insert(uuid).inserted {
              let image = DebugMeta()
              image.type = "macho"
              image.debugID = uuid.uuidString
              image.codeFile = binaryName
              image.imageAddress = imageAddress
              images.append(image)
            }
          }
        }
        frames.append(frame)
      }
      frameCount += frames.count
      let thread = SentryThread(threadId: NSNumber(value: index))
      thread.stacktrace = SentryStacktrace(frames: frames, registers: [:])
      thread.crashed = NSNumber(value: callStack.threadAttributed == true)
      threads.append(thread)
    }
    guard frameCount > 0,
      let exceptionThread = threads.first(where: { $0.crashed?.boolValue == true })
        ?? threads.first
    else { throw ConversionError.noFrames }

    let mechanism = Mechanism(type: Self.mechanism)
    mechanism.handled = false
    mechanism.synthetic = true
    var details: [String] = []
    if let exceptionType = crash?.exceptionType {
      let name =
        switch exceptionType {
        case Int(EXC_CRASH): "EXC_CRASH"
        case Int(EXC_RESOURCE): "EXC_RESOURCE"
        case Int(EXC_GUARD): "EXC_GUARD"
        default: "Mach exception \(exceptionType)"
        }
      details.append(name)
    }
    if let signal = crash?.signal {
      var signalMeta: [String: Any] = ["number": signal]
      if signal == Int(SIGKILL) {
        signalMeta["name"] = "SIGKILL"
        details.append("SIGKILL")
      } else {
        details.append("signal \(signal)")
      }
      let meta = MechanismContext()
      meta.signal = signalMeta
      mechanism.meta = meta
    }
    let summary =
      details.isEmpty
      ? termination.title : "\(termination.title) (\(details.joined(separator: ", ")))"
    let exception = Exception(value: summary, type: Self.mechanism)
    exception.mechanism = mechanism
    exception.stacktrace = exceptionThread.stacktrace
    exception.threadId = exceptionThread.threadId

    let environment = report.environment
    let version = String(environment.applicationVersion.prefix(64))
    let build = String(environment.applicationBuildVersion.prefix(64))
    let bundleIdentifier = String(environment.bundleIdentifier.prefix(64))
    // Matches the form iOS gives its own version, such as "iPhone OS 26.1 (23B85)".
    var osVersion = [environment.osVersion.platform, environment.osVersion.number]
    if !environment.osVersion.buildNumber.isEmpty {
      osVersion.append("(\(environment.osVersion.buildNumber))")
    }
    // Early MetricKit 27 lacks the Equatable that the SDK gives its report types, so comparing one,
    // even with nil, would keep the app from launching there.
    if case .some = crash?.exceptionReason {
      attachments = []
      attachmentStatus = "omitted_exception_message"
    } else if json.count > Self.maximumAttachmentBytes {
      attachments = []
      attachmentStatus = "omitted_over_limit"
    } else {
      attachments = [
        Sentry.Attachment(
          data: json,
          filename: "metrickit-crash-diagnostic.json",
          contentType: "application/json"
        )
      ]
      attachmentStatus = "included"
    }

    var context: [String: Any] = [
      "termination": termination.rawValue,
      "attribution": "diagnostic_metadata",
      "observation": "delivery_launch",
      "deliverySessionID": FileLogHandler.sessionID,
      "appVersion": version,
      "appBuild": build,
      "osVersion": String(
        osVersion.filter { !$0.isEmpty }.joined(separator: " ").prefix(64)
      ),
      "platformArchitecture": String(environment.platformArchitecture.prefix(64)),
      "deviceType": String(environment.deviceType.prefix(64)),
      "bundleIdentifier": bundleIdentifier,
      "periodStart": report.timeRange.start.ISO8601Format(),
      "periodEnd": report.timeRange.end.ISO8601Format(),
      "threads": threads.count,
      "omittedThreads": tree.callStackThreads.count - threads.count,
      "frames": frameCount,
      "truncatedThreads": truncatedThreads,
      "rawPayloadBytes": json.count,
      "rawPayloadAttachment": attachmentStatus,
    ]
    if let pid = environment.processID { context["pid"] = pid }
    if let exceptionType = crash?.exceptionType { context["exceptionType"] = exceptionType }
    if let exceptionCode = crash?.exceptionCode { context["exceptionCode"] = exceptionCode }
    if let signal = crash?.signal { context["signal"] = signal }
    if let terminationReason = crash?.terminationReason {
      context["terminationReason"] =
        String(terminationReason.rawValue.prefix(Self.maximumReasonLength))
    }
    if let terminationCategory = crash?.terminationCategory {
      context["terminationCategory"] = String(terminationCategory.rawValue.prefix(64))
    }
    if let exceptionReason = crash?.exceptionReason {
      context["objectiveCException"] = [
        "name": String(exceptionReason.exceptionName.prefix(128)),
        "className": String(exceptionReason.className.prefix(128)),
        "type": String(exceptionReason.exceptionType.prefix(128)),
      ]
    }

    let event = Sentry.Event(level: .fatal)
    event.timestamp = report.timeRange.start
    event.exceptions = [exception]
    event.threads = threads
    event.debugMeta = images
    event.releaseName = "\(bundleIdentifier)@\(version)+\(build)"
    event.dist = build
    event.fingerprint = ["{{ default }}", "metrickit-crash", termination.rawValue]
    event.tags = ["metrickit-crash": termination.rawValue]
    event.context = [
      "app": ["app_version": version, "app_build": build],
      "metrickit_crash": context,
      "launch_timeline": launchTimeline,
    ]
    self.event = event
    self.frameCount = frameCount
  }

  // MetricKit roots each crash call stack at the crashing frame and nests each
  // caller in subFrames; reversing the most-sampled chain yields Sentry's
  // caller-to-callee frame order.
  private static func callerFirstPath(
    _ roots: ContiguousArray<CallStackFrame>
  ) -> [CallStackFrame] {
    var path: [CallStackFrame] = []
    var candidates = roots
    while let next = candidates.max(by: { ($0.sampleCount ?? 0) < ($1.sampleCount ?? 0) }) {
      path.append(next)
      candidates = next.subFrames
    }
    return path.reversed()
  }

  private static func hex(_ value: UInt64) -> String { "0x" + String(value, radix: 16) }
}
