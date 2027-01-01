// Copyright Justin Bishop, 2026

import XCTest

// An audit whose check threw, as when it ran out of time. XCTest's own error doesn't say which check
// that was, and bin/check-ios reads the name here to tell whether a slow Mac explains the failure.
struct AuditFailure: Error, CustomStringConvertible {
  let check: String
  let reason: String

  var description: String { "The audit failed in its \(check) check: \(reason)" }
}

extension XCUIAccessibilityAuditType {
  fileprivate var checkName: String {
    switch self {
    case .contrast: "contrast"
    case .dynamicType: "Dynamic Type"
    case .textClipped: "clipped-text"
    case .hitRegion: "hit-region"
    default: "other"
    }
  }
}

// How much of the audit a screen gets.
enum AuditScope {
  // Hit regions, contrast, clipped text, and Dynamic Type.
  case full
  // Hit regions and contrast, for a form or grid longer than the screen. The other two checks enlarge the
  // type, which moves its rows off the screen, and then misread those, some without naming one.
  case longForm
  // Contrast, for a screen that a journey audits again over other colors.
  case contrast

  fileprivate var checks: [XCUIAccessibilityAuditType] {
    switch self {
    case .full: [.hitRegion, .contrast, .textClipped, .dynamicType]
    case .longForm: [.hitRegion, .contrast]
    case .contrast: [.contrast]
    }
  }
}

extension XCUIApplication {
  // Audits the screen, one check at a time, since several at once can run out of time. Use it in place
  // of `performAccessibilityAudit(for:_:)`. In dark mode it checks contrast alone, whatever the scope,
  // since no other check depends on the colors.
  //
  // `measuring` names texts that the contrast check misreads, which this measures itself. The check
  // compares the two commonest colors it finds. Those are two shades of what is behind a text on
  // interactive glass or in a shadow, and a solid icon's color beside a short title. This skips a text
  // that a bar covers, as the check does.
  //
  // `covered` names texts that the header of a sheet covers, where the contrast check reads the header.
  //
  // `pushedOff` names texts that larger type pushes off the screen. The Dynamic Type check can't find
  // them there, and calls their sizes partially unsupported. It calls a fixed size unsupported, which
  // fails even for these.
  //
  // `AuditExemption` holds what it passes over on every screen.
  //
  // It fails a check only when three runs of it in a row each find an issue, and reports the last run's.
  // Contrast can read a row that is still moving, as when Search's banner goes. Clipped text and Dynamic
  // Type lay the screen out at every text size, giving each a fixed moment, so on a busy Mac they can
  // read a row that hasn't caught up.
  @MainActor
  func performPodHavenAudit(
    _ scope: AuditScope = .full,
    measuring: [XCUIElement] = [],
    covered: Set<String> = [],
    pushedOff: Set<String> = [],
    file: StaticString = #filePath,
    line: UInt = #line
  ) throws {
    let cover = AuditCover(top: coverTop, bar: bar)
    let stopped = staticTexts[AuditExemption.stoppedPlayBar]
    let measured =
      measuring.filter { !cover.hides($0) }
      + (stopped.exists && stopped.isHittable ? [stopped] : [])
    try expectContrast(of: measured, atLeast: 4.5, file: file, line: line)

    let exemption = AuditExemption(
      measured: Set(measured.map(\.label)),
      covered: covered,
      pushedOff: pushedOff,
      cover: cover
    )
    let checks = (isDark ? .contrast : scope).checks
    for check in checks where try keepsFailing(check, exemption) {
      try run(check) { issue in
        if exemption.covers(issue) { return true }
        self.report(issue)
        return false
      }
    }
  }

  // Measures texts, which need 4.5:1, or icons, which need 3:1. The audit's contrast check reads only texts.
  @MainActor
  func expectContrast(
    of elements: [XCUIElement],
    atLeast minimum: Double,
    file: StaticString = #filePath,
    line: UInt = #line
  ) throws {
    for element in elements {
      let contrast = try element.contrast()
      XCTAssertGreaterThanOrEqual(
        contrast,
        minimum,
        "\(element)'s contrast",
        file: file,
        line: line
      )
    }
  }

  // The top of the keyboard, or else of the play bar, which the screen scrolls beneath, unless a sheet
  // covers that.
  @MainActor
  private var coverTop: CGFloat? {
    let keyboard = keyboards.firstMatch
    if keyboard.exists { return keyboard.frame.minY }
    let tab = tabBars.buttons.firstMatch
    guard tab.exists, tab.isHittable else { return nil }
    return tabBars.firstMatch.frame.minY - AuditExemption.playBarHeight
  }

  // The navigation bar, unless a sheet covers it.
  @MainActor
  private var bar: AuditCover.Bar? {
    guard let bar = navigationBars.allElementsBoundByIndex.first(where: \.isHittable)
    else { return nil }
    let texts = bar.staticTexts.allElementsBoundByIndex.map(\.label)
    return AuditCover.Bar(bottom: bar.frame.maxY, texts: Set(texts))
  }

  // Runs one check, and names it in the error of one that throws.
  @MainActor
  private func run(
    _ check: XCUIAccessibilityAuditType,
    _ handler: @escaping (XCUIAccessibilityAuditIssue) throws -> Bool
  ) throws {
    do {
      try performAccessibilityAudit(for: check, handler)
    } catch {
      throw AuditFailure(check: check.checkName, reason: error.localizedDescription)
    }
  }

  // Whether two runs of a check in a row each find an issue, which leaves the third to report its own.
  @MainActor
  private func keepsFailing(
    _ check: XCUIAccessibilityAuditType,
    _ exemption: AuditExemption
  ) throws -> Bool {
    for _ in 0..<2 {
      var fails = false
      try run(check) { issue in
        if !exemption.covers(issue) { fails = true }
        return true
      }
      if !fails { return false }
    }
    return true
  }

  // The failure names only the check, so its element goes to the test's log and result.
  @MainActor
  private func report(_ issue: XCUIAccessibilityAuditIssue) {
    let text =
      "Audit issue: \(issue.compactDescription). \(issue.detailedDescription) Element: "
      + (issue.element?.debugDescription ?? "none")
    print(text)
    XCTContext.runActivity(named: "Audit issue") { activity in
      let attachment = XCTAttachment(string: text)
      attachment.name = "Audit issue"
      attachment.lifetime = .keepAlways
      activity.add(attachment)
    }
  }
}

// What the screen scrolls beneath.
@MainActor
struct AuditCover {
  // A navigation bar, and the texts that it shows itself.
  struct Bar {
    let bottom: CGFloat
    let texts: Set<String>
  }

  // The top of the keyboard or the play bar.
  let top: CGFloat?
  let bar: Bar?

  func hides(_ element: XCUIElement) -> Bool {
    if let top, element.frame.maxY > top { return true }
    guard let bar else { return false }
    return element.frame.minY < bar.bottom && !bar.texts.contains(element.label)
  }
}

// The issues that the audit passes over, each for its element and reason.
@MainActor
struct AuditExemption {
  static let stoppedPlayBar = "No episode selected"
  // With the gap between it and the tab bar.
  static let playBarHeight: CGFloat = 56

  // How Search's banner begins while it looks for picks. It is on glass, as `measuring` texts can be, but
  // can go at any moment, before its contrast could be measured.
  private static let searchBanner = "Finding top picks"

  // An empty list's title, which the system draws in its label color, with an icon above it that the
  // contrast check reads instead.
  private static let emptyTitle = "No Transcriptions"

  // Texts that stop growing at a large text size on purpose, and so fail the Dynamic Type check.
  private static let limited: Set<String> = [
    // `PlayBar`, whose height the tab view fixes.
    stoppedPlayBar,
    // Podcast Detail's header, along with its title.
    "Show Details", "Show Episodes",
    // Podcast Detail's metadata, along with its date and count.
    "Weekly", "Episodes",
    // Episode Detail's metadata, along with its date and length.
    "Published", "Duration",
  ]
  // The title of an episode's or podcast's row, of the cards above Up Next and the Transcription
  // Queue, and of Podcast Detail's header.
  private static let titles = Set(SampleTitles.episodes + SampleTitles.podcasts)
  // What those rows, those cards, and a detail screen's metadata say below a title: a date, a length, a
  // count, or a percentage. So does Up Next's total time, in a navigation bar, whose text iOS stops
  // enlarging.
  private static let details = /\d+\/\d+\/\d+( \d+:\d+ [AP]M)?|(\d+h )?\d+m \d+s|\d+( Ep|%)?/

  // The icons of a row, by symbol, since Apple words their labels.
  private static let rowIcons: Set<String> = [
    "arrow.down.circle.fill", "calendar.badge.clock", "clock", "hourglass", "line.3.horizontal",
    "play.circle", "text.line.first.and.arrowtriangle.forward",
  ]

  // The class of the system's search field, which the clipped text check can name without the element.
  private static let searchField = "UISearchBarTextField"

  let measured: Set<String>
  let covered: Set<String>
  let pushedOff: Set<String>
  let cover: AuditCover

  func covers(_ issue: XCUIAccessibilityAuditIssue) -> Bool {
    guard let element = issue.element else {
      return issue.auditType == .textClipped && issue.detailedDescription.contains(Self.searchField)
    }
    let label = element.label
    switch issue.auditType {
    case .contrast:
      // The check reads a bar or the keyboard over a text beneath it.
      return measured.contains(label) || covered.contains(label)
        || label == Self.emptyTitle || label.hasPrefix(Self.searchBanner) || cover.hides(element)
    case .dynamicType:
      return issue.compactDescription.contains("partially unsupported")
        && (Self.limited.contains(label) || Self.isInRow(label) || pushedOff.contains(label))
    case .textClipped:
      // The system's search field and a form's one-line field scroll their text.
      return element.elementType == .searchField || element.elementType == .textField
    case .hitRegion:
      // A touch anywhere on a row or the On Deck card reaches all of it, so the check takes each text
      // and icon in it for a control. A button of the same name, such as Episode Detail's podcast, is one.
      return element.elementType != .button
        && (Self.rowIcons.contains(element.identifier) || Self.isInRow(label))
    default:
      return false
    }
  }

  private static func isInRow(_ label: String) -> Bool {
    titles.contains(label) || label.wholeMatch(of: details) != nil
  }
}

extension XCUIElement {
  // The contrast once two screenshots in a row agree on it, since glass darkens for a moment at a tap.
  @MainActor
  fileprivate func contrast() throws -> Double {
    let deadline = Date(timeIntervalSinceNow: Self.patience)
    var last = try shownContrast()
    while Date.now < deadline {
      let contrast = try shownContrast()
      if contrast == last { return contrast }
      last = contrast
    }
    XCTFail("\(self) never held still")
    return last
  }

  // The WCAG contrast ratio between a text or an icon and what is behind it, from the middle of its frame:
  // the commonest color there, and the color whose luminance is farthest from it.
  @MainActor
  private func shownContrast() throws -> Double {
    let pixels = try Pixels(screenshot())
    var counts: [[UInt8]: Int] = [:]
    for y in pixels.height / 4..<pixels.height * 3 / 4 {
      for x in pixels.width / 5..<pixels.width * 4 / 5 {
        counts[pixels[x, y], default: 0] += 1
      }
    }
    let background = Pixels.luminance(try XCTUnwrap(counts.max { $0.value < $1.value }?.key))
    let foreground = try XCTUnwrap(
      counts.keys.map(Pixels.luminance)
        .max { abs($0 - background) < abs($1 - background) }
    )
    return (max(background, foreground) + 0.05) / (min(background, foreground) + 0.05)
  }
}

// The sRGB colors of a screenshot.
struct Pixels {
  let width: Int
  let height: Int
  private let bytes: [UInt8]

  @MainActor
  init(_ screenshot: XCUIScreenshot) throws {
    let image = try XCTUnwrap(screenshot.image.cgImage)
    let (width, height) = (image.width, image.height)
    var bytes = [UInt8](repeating: 0, count: width * 4 * height)
    let drawn = bytes.withUnsafeMutableBytes { buffer in
      guard
        let context = unsafe CGContext(
          data: buffer.baseAddress,
          width: width,
          height: height,
          bitsPerComponent: 8,
          bytesPerRow: width * 4,
          space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
      else { return false }
      context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
      return true
    }
    XCTAssertTrue(drawn, "A screenshot couldn't be drawn")
    (self.width, self.height, self.bytes) = (width, height, bytes)
  }

  subscript(x: Int, y: Int) -> [UInt8] {
    let start = (y * width + x) * 4
    return Array(bytes[start..<start + 3])
  }

  // WCAG's relative luminance.
  static func luminance(_ rgb: [UInt8]) -> Double {
    let linear = rgb.map { channel in
      let value = Double(channel) / 255
      return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
    }
    return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
  }
}
