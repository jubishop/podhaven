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

extension XCUIApplication {
  // Audits the screen for hit regions, contrast, clipped text, and Dynamic Type, one check at a time,
  // since several at once can run out of time. Use it in place of `performAccessibilityAudit(for:_:)`.
  //
  // `onGlass` names texts on interactive glass. The contrast check compares the two commonest colors
  // it finds, which there are two shades of the glass, so this measures those texts itself.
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
    onGlass: [XCUIElement] = [],
    pushedOff: Set<String> = [],
    file: StaticString = #filePath,
    line: UInt = #line
  ) throws {
    let stopped = staticTexts[AuditExemption.stoppedPlayBar]
    let measured = onGlass + (stopped.exists && stopped.isHittable ? [stopped] : [])
    for text in measured {
      let contrast = try text.textContrast()
      XCTAssertGreaterThanOrEqual(contrast, 4.5, "\(text)'s contrast", file: file, line: line)
    }

    let exemption = AuditExemption(
      measured: Set(measured.map(\.label)),
      pushedOff: pushedOff,
      coverTop: coverTop
    )
    let checks = [XCUIAccessibilityAuditType.hitRegion, .contrast, .textClipped, .dynamicType]
    for check in checks where try keepsFailing(check, exemption) {
      try run(check) { issue in
        if exemption.covers(issue) { return true }
        self.report(issue)
        return false
      }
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

// The issues that the audit passes over, each for its element and reason.
@MainActor
struct AuditExemption {
  static let stoppedPlayBar = "No episode selected"
  // With the gap between it and the tab bar.
  static let playBarHeight: CGFloat = 56

  // How Search's banner begins while it looks for picks. It is on glass, as `onGlass` texts are, but
  // can go at any moment, before its contrast could be measured.
  private static let searchBanner = "Finding top picks"

  // Texts that stop growing at a large text size on purpose, and so fail the Dynamic Type check.
  private static let limited: Set<String> = [
    // `PlayBar`, whose height the tab view fixes.
    stoppedPlayBar,
    // Podcast Detail's header, along with its title.
    "Show Details",
    // Episode Detail's metadata, along with its date and length.
    "Published", "Duration",
  ]
  // The title of an episode's or podcast's row, of the On Deck card, and of Podcast Detail's header.
  private static let titles = Set(SampleTitles.episodes + SampleTitles.podcasts)
  // What those rows, that card, and Episode Detail's metadata say below a title: a date, a length, or
  // a count. So does Up Next's total time, in a navigation bar, whose text iOS stops enlarging.
  private static let details = /\d+\/\d+\/\d+( \d+:\d+ [AP]M)?|(\d+h )?\d+m \d+s|\d+ Ep/

  // The icons of a row, by symbol, since Apple words their labels.
  private static let rowIcons: Set<String> = [
    "arrow.down.circle.fill", "calendar.badge.clock", "clock", "hourglass", "line.3.horizontal",
    "play.circle", "text.line.first.and.arrowtriangle.forward",
  ]

  // The class of the system's search field, which the clipped text check can name without the element.
  private static let searchField = "UISearchBarTextField"

  let measured: Set<String>
  let pushedOff: Set<String>
  let coverTop: CGFloat?

  func covers(_ issue: XCUIAccessibilityAuditIssue) -> Bool {
    guard let element = issue.element else {
      return issue.auditType == .textClipped && issue.detailedDescription.contains(Self.searchField)
    }
    let label = element.label
    switch issue.auditType {
    case .contrast:
      // The check reads the play bar or the keyboard over a text beneath it.
      return measured.contains(label) || label.hasPrefix(Self.searchBanner)
        || coverTop.map { element.frame.maxY > $0 } ?? false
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
  // The WCAG contrast ratio between a text and what is behind it, from the middle of its frame: the
  // commonest color there, and the color whose luminance is farthest from it.
  @MainActor
  fileprivate func textContrast() throws -> Double {
    let image = try XCTUnwrap(screenshot().image.cgImage)
    let side = (width: image.width, height: image.height)
    let bytesPerRow = side.width * 4
    var pixels = [UInt8](repeating: 0, count: bytesPerRow * side.height)
    let drawn = pixels.withUnsafeMutableBytes { buffer in
      guard
        let context = unsafe CGContext(
          data: buffer.baseAddress,
          width: side.width,
          height: side.height,
          bitsPerComponent: 8,
          bytesPerRow: bytesPerRow,
          space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
      else { return false }
      context.draw(image, in: CGRect(x: 0, y: 0, width: side.width, height: side.height))
      return true
    }
    XCTAssertTrue(drawn, "\(self)'s screenshot couldn't be drawn")

    var counts: [[UInt8]: Int] = [:]
    for y in side.height / 4..<side.height * 3 / 4 {
      for x in side.width / 5..<side.width * 4 / 5 {
        let pixel = y * bytesPerRow + x * 4
        counts[Array(pixels[pixel..<pixel + 3]), default: 0] += 1
      }
    }
    let background = Self.luminance(try XCTUnwrap(counts.max { $0.value < $1.value }?.key))
    let text = try XCTUnwrap(
      counts.keys.map(Self.luminance)
        .max { abs($0 - background) < abs($1 - background) }
    )
    return (max(background, text) + 0.05) / (min(background, text) + 0.05)
  }

  // WCAG's relative luminance.
  private static func luminance(_ rgb: [UInt8]) -> Double {
    let linear = rgb.map { channel in
      let value = Double(channel) / 255
      return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
    }
    return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
  }
}
