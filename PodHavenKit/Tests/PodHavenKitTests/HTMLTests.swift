// Copyright Justin Bishop, 2025

import Foundation
import PodHavenData
import PodHavenKit
import PodHavenKitTesting
import SwiftUI
import Testing

#if canImport(UIKit)
import UIKit
#endif

@Suite("of HTML Regex tests")
@MainActor class HTMLTests {
  @Test("that entity-only strings build attributed output")
  func testEntityOnlyBuildAttributedString() throws {
    let html = "Plain entities: &amp; &lt; &gt; &ldquo;quoted&rdquo; &mdash; no tags."
    guard
      let attributed = HTMLContent.attributedString(
        html: html,
        font: .body
      )
    else {
      Issue.record("Expected attributed string for entity-only input")
      return
    }

    #expect(String(attributed.characters) == "Plain entities: & < > \"quoted\" — no tags.")
  }

  @Test("that NBSP decodes to a non-breaking space")
  func testNBSPDecoding() throws {
    let html = "A&nbsp;B"
    guard
      let attributed = HTMLContent.attributedString(
        html: html,
        font: .body
      )
    else {
      Issue.record("Expected attributed string for NBSP entity")
      return
    }

    #expect(String(attributed.characters) == "A\u{00A0}B")
  }

  #if canImport(UIKit)
  @Test("that nested formatting keeps expected ranges")
  func testNestedFormatting() throws {
    let html = "<b>bold <i>italic</i> bold</b>"
    guard
      let attributed = HTMLContent.attributedString(
        html: html,
        font: .body
      )
    else {
      Issue.record("Failed to build attributed string")
      return
    }

    let string = String(attributed.characters)
    #expect(string == "bold italic bold")

    let nsAttributed = NSAttributedString(attributed)
    let expectedItalicRange = (nsAttributed.string as NSString).range(of: "italic")
    #expect(expectedItalicRange.location != NSNotFound)

    var detectedItalic = false

    unsafe nsAttributed.enumerateAttributes(in: expectedItalicRange) { attributes, _, _ in
      let font = attributes[.font] as? UIFont
      if let font {
        #expect(font.fontDescriptor.symbolicTraits.contains(.traitBold))
        if font.fontDescriptor.symbolicTraits.contains(.traitItalic) {
          detectedItalic = true
        }
      }

      if let obliqueness = attributes[.obliqueness] as? NSNumber, obliqueness.doubleValue != 0 {
        detectedItalic = true
      }
    }

    #expect(detectedItalic)
  }
  #endif

  @Test("that base fonts respect injected font weight")
  func testFontWeightEnvironmentSupport() throws {
    let html = "plain <b>bold</b>"
    let baseFont = Font.system(.title, design: .default).weight(.semibold)
    guard
      let attributed = HTMLContent.attributedString(
        html: html,
        font: baseFont
      )
    else {
      Issue.record("Failed to build attributed string")
      return
    }

    guard let baseRun = attributed.runs.first else {
      Issue.record("Attributed string unexpectedly empty")
      return
    }

    let baseFontAttribute = baseRun.attributes[AttributeScopes.SwiftUIAttributes.FontAttribute.self]
    #expect(baseFontAttribute == baseFont)

    let boldRun = attributed.runs.first { run in
      let runSubstring = String(attributed[run.range].characters)
      return runSubstring.contains("bold")
    }
    #expect(boldRun != nil)
    let boldFontAttribute = boldRun?
      .attributes[AttributeScopes.SwiftUIAttributes.FontAttribute.self]
    #expect(boldFontAttribute == baseFont.weight(.bold))
  }

  @Test("that environment font scaling is applied")
  func testEnvironmentFontScaling() throws {
    let html = "<b>Scaling</b> check"

    guard
      let bodyAttributed = HTMLContent.attributedString(html: html, font: .body),
      let largeAttributed = HTMLContent.attributedString(html: html, font: .largeTitle)
    else {
      Issue.record("Failed to build attributed strings for scaling test")
      return
    }

    let bodyFontAttribute = bodyAttributed.runs.first?
      .attributes[AttributeScopes.SwiftUIAttributes.FontAttribute.self]
    let largeFontAttribute = largeAttributed.runs.first?
      .attributes[AttributeScopes.SwiftUIAttributes.FontAttribute.self]

    #expect(bodyFontAttribute != nil)
    #expect(largeFontAttribute != nil)
    if let bodyFontAttribute, let largeFontAttribute {
      #expect(bodyFontAttribute != largeFontAttribute)
    }
  }

  @Test("that links keep link styling isolated")
  func testLinkStylingIsolation() throws {
    let url = URL.valid("https://example.com")
    let html = "<a href=\"https://example.com\"><u><b>Bold Link</b></u></a> after"
    guard
      let attributed = HTMLContent.attributedString(
        html: html,
        font: .body
      )
    else {
      Issue.record("Failed to build attributed string")
      return
    }

    let nsAttributed = NSAttributedString(attributed)
    #expect(Self.link(for: "Bold Link", in: attributed).url == url)

    if let swiftRange = attributed.range(of: "Bold Link") {
      let linkSlice = attributed[swiftRange]
      #expect(linkSlice.underlineStyle == .single)
    } else {
      Issue.record("Unable to locate 'Bold Link' substring in AttributedString")
    }

    let trailingRange = (nsAttributed.string as NSString).range(of: "after")
    #expect(trailingRange.location != NSNotFound)
    let trailingLink = unsafe nsAttributed.attribute(
      .link,
      at: trailingRange.location,
      effectiveRange: nil
    )
    #expect(trailingLink == nil)
  }

  @Test("that strike tags apply strikethrough")
  func testStrikeTagAppliesStrikethrough() throws {
    let html = "<s>Removed</s> text"
    guard
      let attributed = HTMLContent.attributedString(
        html: html,
        font: .body
      )
    else {
      Issue.record("Failed to build attributed string")
      return
    }

    let nsAttributed = NSAttributedString(attributed)
    let strikeRange = (nsAttributed.string as NSString).range(of: "Removed")
    #expect(strikeRange.location != NSNotFound)
    if let swiftRange = attributed.range(of: "Removed") {
      let strikeSlice = attributed[swiftRange]
      #expect(strikeSlice.strikethroughStyle == .single)
    } else {
      Issue.record("Unable to locate 'Removed' substring in AttributedString")
    }
  }

  @Test("that mark tags apply background highlighting")
  func testMarkTagHighlight() throws {
    let html = "<mark>Important</mark> note"
    guard
      let attributed = HTMLContent.attributedString(
        html: html,
        font: .body
      )
    else {
      Issue.record("Failed to build attributed string")
      return
    }

    if let swiftRange = attributed.range(of: "Important") {
      let markSlice = attributed[swiftRange]
      #expect(markSlice.backgroundColor != nil)
    } else {
      Issue.record("Unable to locate 'Important' substring in AttributedString")
    }
  }

  @Test("that paragraph preprocessing trims whitespace correctly")
  func testParagraphWhitespaceHandling() throws {
    let html = "  <p>First paragraph.</p>\n\n<p>Second paragraph.</p>   <br/>  Line break.  "
    guard
      let attributed = HTMLContent.attributedString(
        html: html,
        font: .body
      )
    else {
      Issue.record("Failed to build attributed string")
      return
    }

    let string = String(attributed.characters)
    #expect(
      string
        == """
        First paragraph.

        Second paragraph.

        Line break.
        """
        .trimmingCharacters(in: .whitespacesAndNewlines)
    )
  }

  @Test("that empty and whitespace HTML yield expected results")
  func testEmptyAndWhitespaceHTML() throws {
    #expect(HTMLContent.attributedString(html: "", font: .body) == nil)
    #expect(
      HTMLContent.attributedString(
        html: "   \n\t   ",
        font: .body
      ) == nil
    )
  }

  @Test("that empty tags collapse correctly")
  func testEmptyTags() throws {
    let html = "<p></p><b></b><i></i>"
    let attributed = HTMLContent.attributedString(
      html: html,
      font: .body
    )
    #expect(attributed?.characters.isEmpty == true)
  }

  @Test("that link URLs preserve original casing")
  func testLinkURLPreservesCasing() throws {
    let html = "<a href=\"https://Example.com/CaseSensitive\">Example</a>"
    guard
      let attributed = HTMLContent.attributedString(
        html: html,
        font: .body
      )
    else {
      Issue.record("Expected attributed string to be created for anchor tag")
      return
    }

    let link = Self.link(for: "Example", in: attributed).url
    #expect(link?.absoluteString == "https://Example.com/CaseSensitive")
  }

  // MARK: - List Tests

  @Test("that well-formed lists convert to bullets")
  func testWellFormedList() throws {
    let html = "<ul><li>First item</li><li>Second item</li><li>Third item</li></ul>"
    guard
      let attributed = HTMLContent.attributedString(
        html: html,
        font: .body
      )
    else {
      Issue.record("Failed to build attributed string")
      return
    }

    let string = String(attributed.characters)
    #expect(string.contains("• First item"))
    #expect(string.contains("• Second item"))
    #expect(string.contains("• Third item"))
  }

  @Test("that list items preserve nested formatting tags")
  func testListWithFormattedContent() throws {
    // This test verifies that HTML formatting tags inside list items
    // are preserved and processed correctly. The actual bold/italic rendering
    // is tested in testNestedFormatting; here we just ensure the tags survive
    // list preprocessing.
    let html = "<ul><li><b>Bold</b></li><li><i>Italic</i></li></ul>"
    guard
      let attributed = HTMLContent.attributedString(
        html: html,
        font: .body
      )
    else {
      Issue.record("Failed to build attributed string")
      return
    }

    let string = String(attributed.characters)
    #expect(string.contains("• Bold"))
    #expect(string.contains("• Italic"))

    // Verify that the attributed string has multiple font runs (indicating formatting was applied)
    #expect(attributed.runs.count > 1)
  }

  @Test("that list items can contain links")
  func testListWithLinks() throws {
    let html = "<ul><li>Item with <a href=\"https://example.com\">link</a></li></ul>"
    guard
      let attributed = HTMLContent.attributedString(
        html: html,
        font: .body
      )
    else {
      Issue.record("Failed to build attributed string")
      return
    }

    let string = String(attributed.characters)
    #expect(string.contains("• Item with link"))

    #expect(Self.link(for: "link", in: attributed).url == URL.valid("https://example.com"))
  }

  @Test("that unclosed list items still convert to bullets")
  func testUnclosedListItems() throws {
    let html = "<ul><li>First item<li>Second item<li>Third item"
    guard
      let attributed = HTMLContent.attributedString(
        html: html,
        font: .body
      )
    else {
      Issue.record("Failed to build attributed string")
      return
    }

    let string = String(attributed.characters)
    #expect(string.contains("• First item"))
    #expect(string.contains("• Second item"))
    #expect(string.contains("• Third item"))
  }

  @Test("that mixed closed and unclosed list items work")
  func testMixedClosedAndUnclosedListItems() throws {
    let html = "<ul><li>Closed item</li><li>Unclosed item<li>Another closed</li>"
    guard
      let attributed = HTMLContent.attributedString(
        html: html,
        font: .body
      )
    else {
      Issue.record("Failed to build attributed string")
      return
    }

    let string = String(attributed.characters)
    #expect(string.contains("• Closed item"))
    #expect(string.contains("• Unclosed item"))
    #expect(string.contains("• Another closed"))
  }

  @Test("that orphan list items without ul tags work")
  func testOrphanListItems() throws {
    let html = "<p>Text before</p><li>Orphan item</li><p>Text after</p>"
    guard
      let attributed = HTMLContent.attributedString(
        html: html,
        font: .body
      )
    else {
      Issue.record("Failed to build attributed string")
      return
    }

    let string = String(attributed.characters)
    #expect(string.contains("Text before"))
    #expect(string.contains("• Orphan item"))
    #expect(string.contains("Text after"))
  }

  @Test("that lists work with surrounding paragraphs")
  func testListInContext() throws {
    let html = "<p>Introduction:</p><ul><li>First</li><li>Second</li></ul><p>Conclusion.</p>"
    guard
      let attributed = HTMLContent.attributedString(
        html: html,
        font: .body
      )
    else {
      Issue.record("Failed to build attributed string")
      return
    }

    let string = String(attributed.characters)
    #expect(string.contains("Introduction:"))
    #expect(string.contains("• First"))
    #expect(string.contains("• Second"))
    #expect(string.contains("Conclusion."))
  }

  @Test("that lists decode HTML entities correctly")
  func testListWithEntities() throws {
    let html = "<ul><li>Item with &amp; symbol</li><li>Em dash &mdash; here</li></ul>"
    guard
      let attributed = HTMLContent.attributedString(
        html: html,
        font: .body
      )
    else {
      Issue.record("Failed to build attributed string")
      return
    }

    let string = String(attributed.characters)
    #expect(string.contains("• Item with & symbol"))
    #expect(string.contains("• Em dash — here"))
  }

  @Test("that ordered lists convert to numbered items")
  func testOrderedList() throws {
    let html = "<ol><li>First</li><li>Second</li><li>Third</li></ol>"
    guard
      let attributed = HTMLContent.attributedString(
        html: html,
        font: .body
      )
    else {
      Issue.record("Failed to build attributed string")
      return
    }

    let string = String(attributed.characters)
    #expect(string.contains("1. First"))
    #expect(string.contains("2. Second"))
    #expect(string.contains("3. Third"))
  }

  @Test("that list items are separated even when missing closing tags")
  func testUnclosedListItemSeparation() throws {
    let html = "<ul><li>First<li>Second<li>Third</ul>"
    guard
      let attributed = HTMLContent.attributedString(
        html: html,
        font: .body
      )
    else {
      Issue.record("Failed to build attributed string")
      return
    }

    let string = String(attributed.characters)
    let lines = string.components(separatedBy: "\n").filter { !$0.isEmpty }
    #expect(lines.count >= 3)
  }

  @Test("that empty list items are handled")
  func testEmptyListItems() throws {
    let html = "<ul><li></li><li>Content</li><li></li></ul>"
    guard
      let attributed = HTMLContent.attributedString(
        html: html,
        font: .body
      )
    else {
      Issue.record("Failed to build attributed string")
      return
    }

    let string = String(attributed.characters)
    #expect(string.contains("• Content"))
  }

  // MARK: - Tag Attribute Tolerance

  @Test("that formatting tags with attributes still apply styles")
  func testFormattingTagsWithAttributes() throws {
    let html = "<b class=\"hero\">Bold</b> <i style=\"font-style: italic\">Italic</i>"
    guard
      let attributed = HTMLContent.attributedString(
        html: html,
        font: .body
      )
    else {
      Issue.record("Failed to build attributed string")
      return
    }

    let boldRun = attributed.runs.first { run in
      String(attributed[run.range].characters).contains("Bold")
    }
    #expect(boldRun != nil)
    let boldFont = boldRun?.attributes[AttributeScopes.SwiftUIAttributes.FontAttribute.self]
    #expect(boldFont == Font.body.weight(.bold))

    let italicRun = attributed.runs.first { run in
      String(attributed[run.range].characters).contains("Italic")
    }
    #expect(italicRun != nil)
    let italicFont = italicRun?.attributes[AttributeScopes.SwiftUIAttributes.FontAttribute.self]
    #expect(italicFont == Font.body.italic())
  }

  @Test("that anchor tags with attributes still resolve links")
  func testAnchorTagWithAttributes() throws {
    let html = "<a class=\"link\" href=\"https://example.com\">Example</a>"
    guard
      let attributed = HTMLContent.attributedString(
        html: html,
        font: .body
      )
    else {
      Issue.record("Failed to build attributed string")
      return
    }

    #expect(Self.link(for: "Example", in: attributed).url == URL.valid("https://example.com"))
  }

  // MARK: - Block Tags

  @Test("that div and heading tags create line breaks")
  func testBlockTagsCreateLineBreaks() throws {
    let html = "<div>Intro</div><h1>Header</h1><div>Body</div>"
    guard
      let attributed = HTMLContent.attributedString(
        html: html,
        font: .body
      )
    else {
      Issue.record("Failed to build attributed string")
      return
    }

    let string = String(attributed.characters)
    let lines = string.components(separatedBy: "\n").filter { !$0.isEmpty }
    #expect(lines.count == 3)
    #expect(lines[0] == "Intro")
    #expect(lines[1] == "Header")
    #expect(lines[2] == "Body")
  }

  @Test("that ul tags without li are stripped cleanly")
  func testUlWithoutLi() throws {
    let html = "<p>Before</p><ul>Just text</ul><p>After</p>"
    guard
      let attributed = HTMLContent.attributedString(
        html: html,
        font: .body
      )
    else {
      Issue.record("Failed to build attributed string")
      return
    }

    let string = String(attributed.characters)
    #expect(string.contains("Before"))
    #expect(string.contains("Just text"))
    #expect(string.contains("After"))
    #expect(!string.contains("<ul>"))
    #expect(!string.contains("</ul>"))
  }

  // MARK: - Paragraph Tests with Attributes

  @Test("that paragraph tags with attributes are handled correctly")
  func testParagraphTagsWithAttributes() throws {
    let html =
      #"<p class="intro">First paragraph<p class="content">Second paragraph<p id="conclusion">Third paragraph"#
    guard
      let attributed = HTMLContent.attributedString(
        html: html,
        font: .body
      )
    else {
      Issue.record("Failed to build attributed string")
      return
    }

    let string = String(attributed.characters)

    // Each paragraph should be on a new line
    let lines = string.components(separatedBy: "\n").filter { !$0.isEmpty }
    #expect(lines.count == 3)
    #expect(lines[0].contains("First paragraph"))
    #expect(lines[1].contains("Second paragraph"))
    #expect(lines[2].contains("Third paragraph"))
  }

  @Test("that unclosed paragraph tags with class attributes show line breaks (NPR feed case)")
  func testUnclosedParagraphTagsWithClassAttributes() throws {
    // Real-world example from NPR feed episode 44619c10-6d71-431b-90a6-71951afc14ca
    let html = """
      <p class="readrate">Next year, the Supreme Court will decide whether the President can use a five decade old emergency powers act to shape the U.S. economy.<p class="readrate">Trump invoked the International Emergency Economic Powers Act, or AYEEPA, last spring when he imposed sweeping tariffs of at least 10 percent across all countries.<p class="readrate">Wednesday, the nine justices heard oral arguments in the case.  And however they decide it — the ruling could affect economic policy and presidential power for years to come.
      """

    guard
      let attributed = HTMLContent.attributedString(
        html: html,
        font: .body
      )
    else {
      Issue.record("Failed to build attributed string")
      return
    }

    let string = String(attributed.characters)

    // Verify line breaks exist between paragraphs
    #expect(string.contains("economy.\n"))
    #expect(string.contains("countries.\n"))

    // Verify content is present
    #expect(string.contains("Supreme Court"))
    #expect(string.contains("AYEEPA"))
    #expect(string.contains("Wednesday"))

    // Verify proper separation - should have multiple lines
    let lines = string.components(separatedBy: "\n").filter { !$0.isEmpty }
    #expect(lines.count >= 3, "Expected at least 3 separate paragraphs")
  }

  @Test("that mixed paragraph tags with and without attributes work together")
  func testMixedParagraphTags() throws {
    let html =
      #"<p>Simple paragraph<p class="highlight">Paragraph with class<p id="footer">Another with id"#
    guard
      let attributed = HTMLContent.attributedString(
        html: html,
        font: .body
      )
    else {
      Issue.record("Failed to build attributed string")
      return
    }

    let string = String(attributed.characters)

    // All three should be on separate lines
    let lines = string.components(separatedBy: "\n").filter { !$0.isEmpty }
    #expect(lines.count == 3)
    #expect(lines[0] == "Simple paragraph")
    #expect(lines[1] == "Paragraph with class")
    #expect(lines[2] == "Another with id")
  }

  // MARK: - Auto-detected Links

  private static func link(for urlString: String, in attributed: AttributedString) -> (
    url: URL?, length: Int
  ) {
    let nsAttributed = NSAttributedString(attributed)
    let range = (nsAttributed.string as NSString).range(of: urlString)
    guard range.location != NSNotFound else { return (nil, 0) }
    var effectiveRange = NSRange()
    let value = unsafe nsAttributed.attribute(
      .link,
      at: range.location,
      effectiveRange: &effectiveRange
    )
    return (value as? URL, effectiveRange.length)
  }

  @Test("that bare URLs in plain text become links")
  func testPlainTextURLBecomesLink() throws {
    let html = "Visit https://example.com for details"
    guard let attributed = HTMLContent.attributedString(html: html, font: .body) else {
      Issue.record("Expected attributed string once a bare URL is present")
      return
    }

    let detected = Self.link(for: "https://example.com", in: attributed)
    #expect(detected.url == URL(string: "https://example.com"))

    let leading = Self.link(for: "Visit", in: attributed)
    #expect(leading.url == nil)
  }

  @Test("that bare URLs inside HTML descriptions are linked with decoded entities")
  func testHTMLDescriptionAutoLinksBareURL() throws {
    // Mirrors a real feed: <br/> tags and a raw URL whose & is entity-encoded.
    let html =
      "Original post: https://news.ycombinator.com/item?id=123&amp;utm_source=x<br/>Done"
    guard let attributed = HTMLContent.attributedString(html: html, font: .body) else {
      Issue.record("Expected attributed string for HTML description with a bare URL")
      return
    }

    let urlString = "https://news.ycombinator.com/item?id=123&utm_source=x"
    let detected = Self.link(for: urlString, in: attributed)
    #expect(detected.url == URL(string: urlString))
  }

  @Test("that every kind of link in a description has the color of link text")
  func testLinksHaveTheLinkTextColor() async throws {
    let html = "<a href=\"https://anchor.example\">Notes</a>, https://bare.example, and 12:34"
    let attributed = try #require(
      await HTMLContent.descriptionAttributedString(html: html, font: .body, linkTimestamps: true)
    )

    let links = attributed.runs.filter { $0.link != nil }
    #expect(links.count == 3)
    #expect(links.allSatisfy { $0.foregroundColor == .accentText })
  }

  @Test("that trailing punctuation is excluded from the detected link")
  func testTrailingPunctuationExcludedFromLink() throws {
    let html = "See https://example.com."
    guard let attributed = HTMLContent.attributedString(html: html, font: .body) else {
      Issue.record("Expected attributed string for sentence ending in a URL")
      return
    }

    let detected = Self.link(for: "https://example.com", in: attributed)
    #expect(detected.url == URL(string: "https://example.com"))
    #expect(detected.length == ("https://example.com" as NSString).length)
  }

  @Test("that existing anchors are not double-linked by auto-detection")
  func testAutoLinkLeavesExistingAnchors() throws {
    let html =
      "<a href=\"https://anchor.example\">click</a> then visit https://bare.example"
    guard let attributed = HTMLContent.attributedString(html: html, font: .body) else {
      Issue.record("Failed to build attributed string")
      return
    }

    let anchor = Self.link(for: "click", in: attributed)
    #expect(anchor.url == URL(string: "https://anchor.example"))

    let bare = Self.link(for: "https://bare.example", in: attributed)
    #expect(bare.url == URL(string: "https://bare.example"))
  }

  @Test("that emails and bare domains are not auto-linked")
  func testEmailsAndBareDomainsNotLinked() throws {
    let html = "Reach team@wondercraft.ai or read swift.org or visit https://apple.com"
    guard let attributed = HTMLContent.attributedString(html: html, font: .body) else {
      Issue.record("Expected attributed string because an http URL is present")
      return
    }

    #expect(Self.link(for: "team@wondercraft.ai", in: attributed).url == nil)
    #expect(Self.link(for: "swift.org", in: attributed).url == nil)
    #expect(
      Self.link(for: "https://apple.com", in: attributed).url == URL(string: "https://apple.com")
    )
  }

  @Test("that plain text without a URL still falls back to nil")
  func testPlainTextWithoutURLReturnsNil() throws {
    #expect(
      HTMLContent.attributedString(html: "Just plain text here", font: .body) == nil
    )
  }
}

@Suite("of HTMLText description rendering")
struct HTMLTextDescriptionTests {
  // Collects (display text, decoded raw timestamp) for every run carrying a
  // timestamp-scheme link.
  private func timestampLinks(in attributed: AttributedString) -> [(text: String, raw: String)] {
    var result: [(text: String, raw: String)] = []
    for run in attributed.runs {
      guard let url = run.link, let raw = Timestamp.timestamp(fromURL: url) else { continue }
      result.append((String(attributed[run.range].characters), raw))
    }
    return result
  }

  @Test("links a timestamp embedded in prose and round-trips the raw value")
  func linksInlineTimestamp() async throws {
    let html = "We dive in at 12:34 and wrap up near 1:02:15 with Q&amp;A."
    let attributed = try #require(
      await HTMLContent.descriptionAttributedString(html: html, font: .body, linkTimestamps: true)
    )
    let links = timestampLinks(in: attributed)
    #expect(links.count == 2)
    #expect(links.contains { $0.text == "12:34" && $0.raw == "12:34" })
    #expect(links.contains { $0.text == "1:02:15" && $0.raw == "1:02:15" })
  }

  @Test("adds no timestamp links when there are none")
  func noTimestampsNoLinks() async throws {
    let html = "<p>A plain description with <b>bold</b> but no chapters.</p>"
    let attributed = try #require(
      await HTMLContent.descriptionAttributedString(html: html, font: .body, linkTimestamps: true)
    )
    #expect(timestampLinks(in: attributed).isEmpty)
  }

  @Test("preserves a real http link without treating it as a timestamp")
  func preservesRealLink() async throws {
    let html = "Notes at https://example.com and a chapter at 5:30."
    let attributed = try #require(
      await HTMLContent.descriptionAttributedString(html: html, font: .body, linkTimestamps: true)
    )
    let tsLinks = timestampLinks(in: attributed)
    #expect(tsLinks.count == 1)
    #expect(tsLinks.first?.raw == "5:30")
    let hasWebLink = attributed.runs.contains { run in
      run.link?.scheme == "https"
    }
    #expect(hasWebLink)
  }

  @Test("returns nil for empty input")
  func emptyReturnsNil() async throws {
    #expect(
      await HTMLContent.descriptionAttributedString(html: "", font: .body, linkTimestamps: true)
        == nil
    )
  }

  @Test("skips timestamp links when linkTimestamps is false (podcast descriptions)")
  func skipsTimestampLinksWhenDisabled() async throws {
    let html = "Recap, then at 12:34 the main story begins."
    let attributed = try #require(
      await HTMLContent.descriptionAttributedString(html: html, font: .body, linkTimestamps: false)
    )
    #expect(timestampLinks(in: attributed).isEmpty)
  }
}
