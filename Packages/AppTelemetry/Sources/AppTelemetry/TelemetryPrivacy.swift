import Foundation
import Sentry

// Sentry's last look at what it sends, through its beforeSend, beforeBreadcrumb, beforeSendSpan,
// beforeSendLog, and beforeSendMetric callbacks. Sentry is set to collect no personal data, and this
// removes any that slips through: the user keeps only the opaque ID the app set, a URL loses its
// credentials, query, and fragment, a path the ID of the app's folder, and the device keeps no name or
// ID. Beyond its URLs and paths, what the app itself writes, such as messages, error details, and
// breadcrumb data, is the app's to scrub through its processEvent and processBreadcrumb hooks.
enum TelemetryPrivacy {
  // Breadcrumb and span data that holds a URL, and data that holds a URL's query or fragment.
  private static let urlKeys: Set<String> = ["url", "to", "from", "http.url", "url.full"]
  private static let droppedKeys: Set<String> = ["http.query", "http.fragment"]
  // What a log or metric can say of the user beyond the ID.
  private static let droppedUserAttributes: Set<String> = [
    "user.name", "user.email", "user.username", "user.ip_address",
  ]
  private static let userIDAttribute = "user.id"
  // In the app's context, a hash of the ID iOS gives the app's maker for the device, the device's
  // model, and the bundle ID, so it is the same in every report from one device.
  static let deviceHash = "device_app_hash"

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

  static func scrub(_ event: Event, _ installation: Installation) -> Event {
    event.user = event.user?.userId.flatMap { installation.isID($0) ? nil : User(userId: $0) }
    if let request = event.request {
      let scrubbed = SentryRequest()
      scrubbed.url = request.url.map(reduce)
      scrubbed.method = request.method
      scrubbed.bodySize = request.bodySize
      event.request = scrubbed
    }
    event.serverName = nil
    // Contexts include a captured error's user info, which holds a failed request's URL.
    if var context = event.context?.mapValues({ $0.mapValues(reducing(value:)) }) {
      context["device"]?["name"] = nil
      context["app"]?[deviceHash] = nil
      event.context = context
    }
    for exception in event.exceptions ?? [] {
      exception.value = exception.value.map(reducing(text:))
      // A captured error's description and user info, which Sentry copies here too.
      if let mechanism = exception.mechanism {
        mechanism.desc = mechanism.desc.map(reducing(text:))
        mechanism.data = mechanism.data?.mapValues(reducing(value:))
      }
    }
    // The app's own code is in its folder, so every stack and list of loaded images has its path.
    let stacktraces =
      (event.exceptions ?? []).map(\.stacktrace) + (event.threads ?? []).map(\.stacktrace)
      + [event.stacktrace]
    for frame in stacktraces.compactMap(\.self).flatMap(\.frames) {
      frame.package = frame.package.map(droppingFolderIDs(in:))
    }
    for image in event.debugMeta ?? [] {
      image.codeFile = image.codeFile.map(droppingFolderIDs(in:))
    }
    // The scope's own breadcrumbs skip beforeBreadcrumb, so each event's are scrubbed here too.
    event.breadcrumbs = event.breadcrumbs?.compactMap(scrub)
    // Sentry passes a trace's child spans to beforeSendSpan, but its first span only inside the
    // transaction, which has no public property for it.
    if event is Transaction, event.responds(to: Selector(("trace"))),
      let root = event.value(forKey: "trace") as? any Span
    {
      _ = scrub(root)
    }
    return event
  }

  static func scrub(_ breadcrumb: Breadcrumb) -> Breadcrumb? {
    breadcrumb.message = breadcrumb.message.map(reducing(text:))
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
    span.spanDescription = span.spanDescription.map(reducing(text:))
    for (key, value) in span.data {
      if droppedKeys.contains(key) {
        span.removeData(key: key)
      } else if let text = value as? String {
        // Sentry's span of a file being read or written has its whole path.
        span.setData(
          value: urlKeys.contains(key) ? reduce(text) : droppingFolderIDs(in: text),
          key: key
        )
      }
    }
    return span
  }

  static func scrub(_ log: SentryLog, _ installation: Installation) -> SentryLog? {
    for key in droppedUserAttributes {
      log.setAttribute(nil, forKey: key)
    }
    if let id = log.attributes[userIDAttribute]?.value as? String, installation.isID(id) {
      log.setAttribute(nil, forKey: userIDAttribute)
    }
    return log
  }

  static func scrub(_ metric: SentryMetric, _ installation: Installation) -> SentryMetric {
    var metric = metric
    for key in droppedUserAttributes {
      metric.attributes[key] = nil
    }
    if case .string(let id) = metric.attributes[userIDAttribute], installation.isID(id) {
      metric.attributes[userIDAttribute] = nil
    }
    return metric
  }

  // A URL without its credentials, query, and fragment, and a file's without its folder's ID. A path
  // keeps only what comes before them.
  static func reduce(_ url: String) -> String {
    if var components = URLComponents(string: url), components.scheme != nil {
      components.user = nil
      components.password = nil
      components.query = nil
      components.fragment = nil
      if let reduced = components.string { return droppingFolderIDs(in: reduced) }
    }
    return droppingFolderIDs(in: String(url.prefix { $0 != "?" && $0 != "#" }))
  }

  private static var webURL: Regex<Substring> { /https?:\/\/[^\s"'<>]+/.ignoresCase() }

  // The ID of a folder iOS gives an app or its app group. iOS makes it up for each install, and an app
  // group's outlives updates, so it is the same in every report from one install. An iPhone app's
  // data on a Mac has one too, right in the user's Containers folder.
  private static var folderID: Regex<(Substring, Substring)> {
    /(\/Containers\/(?:(?:Bundle|Data|Shared)\/[a-z]+\/)?)[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}\/?/
      .ignoresCase()
  }

  // The names of the folder that macOS keeps for each of a Mac's users, the same in every app, and of
  // the one inside it, in X, that an iPhone app runs from.
  private static var macUserFolder: Regex<(Substring, Substring, Substring?)> {
    /(\/var\/folders\/)[^\/\s]{2}\/[^\/\s]{20,}\/(?:(X\/)[0-9A-F]{8}(?:-[0-9A-F]{4}){3}-[0-9A-F]{12}\/)?/
  }

  // The home folder of a Mac's user, which is named for them, but not a website's path of that form,
  // which follows its host.
  private static var macHomeFolder: Regex<(Substring, Substring)> {
    /(^|[^A-Za-z0-9.-])\/Users\/[^\/\s]+\//
  }

  // Text with the ID of each app's folder, and the name of a Mac's user, out of its paths, which keep
  // the rest: Sentry knows an app's own code by /private/var/containers/Bundle/Application.
  static func droppingFolderIDs(in text: String) -> String {
    // Most text has no such path, and an event can have hundreds of images.
    var text = text
    if text.contains("ontainers/") { text.replace(folderID) { $0.output.1 } }
    if text.contains("/var/folders/") {
      text.replace(macUserFolder) { $0.output.1 + ($0.output.2 ?? "") }
    }
    if text.contains("/Users/") { text.replace(macHomeFolder) { $0.output.1 + "~/" } }
    return text
  }

  // Text, such as a crash reason or a span's "GET <url>", with each web URL in it reduced and each
  // path without its folder's ID.
  static func reducing(text: String) -> String {
    droppingFolderIDs(in: text.replacing(webURL) { reduce(String($0.output)) })
  }

  // Data with the text in it, however deeply nested, reduced so.
  static func reducing(value: Any) -> Any {
    switch value {
    case let text as String: reducing(text: text)
    case let dictionary as [String: Any]: dictionary.mapValues(reducing(value:))
    case let array as [Any]: array.map(reducing(value:))
    default: value
    }
  }
}
