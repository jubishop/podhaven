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
