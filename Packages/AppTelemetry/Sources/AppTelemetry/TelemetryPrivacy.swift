import Foundation
import Sentry

// Sentry's last look at what it sends, through its beforeSend, beforeBreadcrumb, beforeSendSpan, and
// beforeSendLog callbacks. Sentry is set to collect no personal data, and this removes any that
// slips through: the user keeps only its opaque ID, a URL loses its credentials, query, and
// fragment, and the device keeps no name. Beyond its URLs, what the app itself writes, such as
// messages, error details, and breadcrumb data, is the app's to scrub through its processEvent and
// processBreadcrumb hooks.
enum TelemetryPrivacy {
  // Breadcrumb and span data that holds a URL, and data that holds a URL's query or fragment.
  private static let urlKeys: Set<String> = ["url", "to", "from", "http.url", "url.full"]
  private static let droppedKeys: Set<String> = ["http.query", "http.fragment"]
  private static let droppedLogAttributes: Set<String> = [
    "user.name", "user.email", "user.username", "user.ip_address",
  ]

  // The mechanisms of exceptions that aren't crashes: errors and failed requests as the app met
  // them, and hangs, terminations, and diagnostics, which Sentry words from measurements alone.
  private static let otherMechanisms: Set<String> = [
    "NSError", "HTTPClientError", "AppHang", "watchdog_termination", "mx_app_launch_diagnostic",
    "mx_cpu_exception", "mx_disk_write_exception", "mx_hang_diagnostic", "mx_memory_exception",
  ]
  // iOS's own report of a crash. Its text is numbers and iOS's termination reason, but the raw
  // diagnostic it attaches can hold the exception's reason.
  private static let metricKitCrash = "MXCrashDiagnostic"
  // The registers that only ever hold addresses of the stack. Any other can hold text itself, since
  // a Swift string of up to 15 bytes sits in two registers, and compilers reuse even the link
  // register. The program counter repeats the top frame's address.
  private static let addressRegisters: Set<String> = ["fp", "sp"]
  private static let noAddress = "0x0000000000000000"

  // Removes the text of a crash, which Sentry's crash handler takes from the exception, the Swift
  // runtime, the registers, and, if the app turns that on, memory near the crash. An exception
  // without a mechanism is one the app wrote, and one whose mechanism is new to this list counts as
  // a crash, so a later SDK's loses its text too.
  static func dropCrashText(from event: Event, _ hint: Hint) {
    let exceptions = event.exceptions ?? []
    for stacktrace in exceptions.map(\.stacktrace) + (event.threads ?? []).map(\.stacktrace) {
      guard let stacktrace else { continue }
      stacktrace.registers = stacktrace.registers.filter { addressRegisters.contains($0.key) }
      // Sentry starts a stack from the program counter and link register, a hang's too, so text in
      // either becomes a frame's address. Code is only at an address in a loaded image, whose own
      // address the frame then has. MetricKit can leave out an image's name, the app's included,
      // so a frame without a package can still be code.
      for frame in stacktrace.frames where (frame.imageAddress ?? noAddress) == noAddress {
        frame.instructionAddress = noAddress
      }
    }

    let crashes = exceptions.filter { exception in
      exception.mechanism.map { !otherMechanisms.contains($0.type) } ?? false
    }
    guard !crashes.isEmpty else { return }
    for crash in crashes where crash.mechanism?.type != metricKitCrash {
      crash.value = nil
      crash.mechanism?.desc = nil
      crash.mechanism?.data = nil
      // The address of a bad access, which the data held too. It is text when the crash followed
      // text as a pointer.
      crash.mechanism?.meta?.machException?["subcode"] = nil
    }
    event.context?["user info"] = nil
    // What Sentry itself attached. The app's own files join later, from its attachments hook.
    hint.attachments = []
  }

  static func scrub(_ event: Event) -> Event {
    event.user = event.user?.userId.map { User(userId: $0) }
    if let request = event.request {
      let scrubbed = SentryRequest()
      scrubbed.url = request.url.map(reduce)
      scrubbed.method = request.method
      scrubbed.bodySize = request.bodySize
      event.request = scrubbed
    }
    event.serverName = nil
    // Contexts include a captured error's user info, which holds a failed request's URL.
    if var context = event.context?.mapValues({ $0.mapValues(reducingURLs(inValue:)) }) {
      context["device"]?["name"] = nil
      event.context = context
    }
    for exception in event.exceptions ?? [] {
      exception.value = exception.value.map(reducingURLs(in:))
      // A captured error's description and user info, which Sentry copies here too.
      if let mechanism = exception.mechanism {
        mechanism.desc = mechanism.desc.map(reducingURLs(in:))
        mechanism.data = mechanism.data?.mapValues(reducingURLs(inValue:))
      }
    }
    // The scope's own breadcrumbs skip beforeBreadcrumb, so each event's are scrubbed here too.
    event.breadcrumbs = event.breadcrumbs?.compactMap(scrub)
    return event
  }

  static func scrub(_ breadcrumb: Breadcrumb) -> Breadcrumb? {
    breadcrumb.message = breadcrumb.message.map(reducingURLs(in:))
    for (key, value) in breadcrumb.data ?? [:] {
      if droppedKeys.contains(key) {
        breadcrumb.setData(value: nil, key: key)
      } else if urlKeys.contains(key), let url = value as? String {
        breadcrumb.setData(value: reduce(url), key: key)
      }
    }
    return breadcrumb
  }

  static func scrub(_ span: any Span) -> (any Span)? {
    span.spanDescription = span.spanDescription.map(reducingURLs(in:))
    for (key, value) in span.data {
      if droppedKeys.contains(key) {
        span.removeData(key: key)
      } else if urlKeys.contains(key), let url = value as? String {
        span.setData(value: reduce(url), key: key)
      }
    }
    return span
  }

  static func scrub(_ log: SentryLog) -> SentryLog? {
    for key in droppedLogAttributes {
      log.setAttribute(nil, forKey: key)
    }
    return log
  }

  // A URL without its credentials, query, and fragment. A path keeps only what comes before them.
  static func reduce(_ url: String) -> String {
    if var components = URLComponents(string: url), components.scheme != nil {
      components.user = nil
      components.password = nil
      components.query = nil
      components.fragment = nil
      if let reduced = components.string { return reduced }
    }
    return String(url.prefix { $0 != "?" && $0 != "#" })
  }

  private static var webURL: Regex<Substring> { /https?:\/\/[^\s"'<>]+/.ignoresCase() }

  // Text, such as a crash reason or a span's "GET <url>", with each web URL in it reduced.
  static func reducingURLs(in text: String) -> String {
    text.replacing(webURL) { reduce(String($0.output)) }
  }

  // Data with each web URL in its strings, however deeply nested, reduced.
  static func reducingURLs(inValue value: Any) -> Any {
    switch value {
    case let text as String: reducingURLs(in: text)
    case let dictionary as [String: Any]: dictionary.mapValues(reducingURLs(inValue:))
    case let array as [Any]: array.map(reducingURLs(inValue:))
    default: value
    }
  }
}
