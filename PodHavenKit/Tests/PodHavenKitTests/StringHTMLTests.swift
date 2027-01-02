// Copyright Justin Bishop, 2025

import PodHavenData
import Testing

@Suite("of HTML in strings")
struct StringHTMLTests {
  // Lets this entity-heavy file read `Self.decode("&amp;")` instead of
  // `"&amp;".decodingHTMLEntities()` on every line.
  private static func decode(_ text: String) -> String {
    text.decodingHTMLEntities()
  }

  @Test("that HTML tag detection works")
  func testHTMLTagDetection() throws {
    #expect("Words with <br/> making new lines".hasHTMLTags() == true)
    #expect("Words with <br /> spaced properly".hasHTMLTags() == true)
    #expect("Gotta love <p> for paragraphs</p>".hasHTMLTags() == true)
    #expect("Normal text discussing 1 < 2 and 4 > 3".hasHTMLTags() == false)
    #expect("If you open a tag <p> but don't close it".hasHTMLTags() == true)
    #expect("Hello, world. New stuff! And, commas; too".hasHTMLTags() == false)
  }

  @Test("that isHTML works for both tags and entities")
  func testIsHTML() throws {
    // Should detect HTML tags
    #expect("Words with <br/> making new lines".isHTML() == true)
    #expect("Gotta love <p> for paragraphs</p>".isHTML() == true)
    #expect("Uppercase <BR/> tag".isHTML() == true)
    #expect("Self closing <img/> tag".isHTML() == true)

    // Should detect HTML tags with attributes
    #expect(#"<p class="readrate">Paragraph text"#.isHTML() == true)
    #expect(#"<div id="container">Content</div>"#.isHTML() == true)
    #expect(#"<a href="https://example.com">Link</a>"#.isHTML() == true)
    #expect(#"<img src="image.jpg" alt="description"/>"#.isHTML() == true)
    #expect(#"<p dir="ltr">Directional text"#.isHTML() == true)

    // Should detect HTML entities
    #expect("Text with &rsquo;quotes&rsquo; here".isHTML() == true)
    #expect("Simple &amp; test".isHTML() == true)
    #expect("Entity only &copy;".isHTML() == true)

    // Should detect both
    #expect("<b>Bold</b> with &rsquo;quotes&rsquo;".isHTML() == true)

    // Should not detect plain text
    #expect("Normal text discussing 1 < 2 and 4 > 3".isHTML() == false)
    #expect("I have this & that; nothing special".isHTML() == false)
  }

  @Test("that strippingHTMLTags removes tags and inserts spaces at boundaries")
  func testStrippingHTMLTags() throws {
    #expect("<p>Hello <b>world</b></p>".strippingHTMLTags() == " Hello  world  ")
    #expect("plain text".strippingHTMLTags() == "plain text")
    #expect("<br/>".strippingHTMLTags() == " ")
    #expect("no<p>tag".strippingHTMLTags() == "no tag")
    // Boundary gap prevents adjacent words from gluing together.
    #expect("a</p><p>b".strippingHTMLTags() == "a  b")
  }

  @Test("that HTML entity detection works correctly")
  func testHTMLEntityDetection() throws {
    // Should detect named entities
    #expect("Text with &rsquo;quotes&rsquo; here".hasHTMLEntities() == true)
    #expect("Simple &amp; test".hasHTMLEntities() == true)
    #expect("&lt; and &gt; symbols".hasHTMLEntities() == true)

    // Should detect numeric entities
    #expect("Number &#8217; entity".hasHTMLEntities() == true)
    #expect("Hex &#x2019; entity".hasHTMLEntities() == true)

    // Should NOT detect non-entity patterns
    #expect("I have this & that; nothing special".hasHTMLEntities() == false)
    #expect("Price $5 & under; great deal!".hasHTMLEntities() == false)
    #expect("Just regular text here".hasHTMLEntities() == false)
    #expect("Missing semicolon &rsquo here".hasHTMLEntities() == false)
    #expect("Missing ampersand rsquo; here".hasHTMLEntities() == false)
  }

  @Test("that HTML entity decoding works correctly")
  func testHTMLEntityDecoding() throws {
    // Test common entities
    #expect(Self.decode("&rsquo;") == "'")
    #expect(Self.decode("&lsquo;") == "'")
    #expect(Self.decode("&rdquo;") == "\"")
    #expect(Self.decode("&ldquo;") == "\"")
    #expect(Self.decode("&mdash;") == "—")
    #expect(Self.decode("&ndash;") == "–")
    #expect(Self.decode("&hellip;") == "…")
    #expect(Self.decode("&amp;") == "&")
    #expect(Self.decode("&lt;") == "<")
    #expect(Self.decode("&gt;") == ">")
    #expect(Self.decode("&quot;") == "\"")

    // Test numeric entities
    #expect(Self.decode("&#8217;") == "’")  // Right single quotation mark
    #expect(Self.decode("&#x2019;") == "’")  // Right single quotation mark (hex)
    #expect(Self.decode("&#8212;") == "—")  // Em dash
    #expect(Self.decode("&#x2014;") == "—")  // Em dash (hex)

    // Test mixed content
    #expect(
      Self.decode("It&rsquo;s &ldquo;amazing&rdquo; &mdash; really!")
        == "It's \"amazing\" — really!"
    )

    // Test multiple entities in one string
    #expect(Self.decode("&amp; &lt; &gt; &quot;test&quot;") == "& < > \"test\"")

    // Test case insensitivity
    #expect(Self.decode("&RSQUO;") == "'")
    #expect(Self.decode("&Mdash;") == "—")
    #expect(Self.decode("&#X2019;") == "’")

    #expect(Self.decode("&COPY;&#169;&#x00A9;") == "©©©")
    let malformed = "&unknown; &#; &#xZZ; &#+169; &#x+41; &amp"
    #expect(Self.decode(malformed) == malformed)
    #expect(Self.decode("&amp;#169; &AMP;#x41;") == "© A")
    let plain = String(repeating: "plain text ", count: 4_096)
    #expect(Self.decode("\(plain)&amp;\(plain)") == "\(plain)&\(plain)")
  }

  @Test("that entity decoding leaves invalid items untouched")
  func testEntityDecodingPassThrough() throws {
    let html = "Mix &#65; valid &#12a; hex &#x1F60A; bad &#xZZ;"
    let decoded = Self.decode(html)
    #expect(decoded.contains("A"))
    #expect(decoded.contains("😊"))
    #expect(decoded.contains("&#12a;"))
    #expect(decoded.contains("&#xZZ;"))
  }

  @Test("that malformed entities are handled gracefully")
  func testMalformedEntities() throws {
    // Test incomplete entities
    #expect(Self.decode("&rsquo") == "&rsquo")  // Missing semicolon
    #expect(Self.decode("&unknown;") == "&unknown;")  // Unknown entity

    // Test malformed numeric entities (should be left unchanged)
    #expect(Self.decode("&#;") == "&#;")  // Empty numeric entity
    #expect(Self.decode("&#abc;") == "&#abc;")  // Invalid numeric entity
    #expect(Self.decode("&#x;") == "&#x;")  // Empty hex entity
    #expect(Self.decode("&#xzz;") == "&#xzz;")  // Invalid hex entity
    #expect(Self.decode("&#9999999;") == "&#9999999;")  // Out of Unicode range
    #expect(Self.decode("&#x110000;") == "&#x110000;")  // Above Unicode max
  }

  @Test("that malformed numeric entities do not block later decoding")
  func testMalformedNumericEntityRecovery() throws {
    let html = "Broken &#123 still decodes &#x2019; end"
    let decoded = Self.decode(html)
    #expect(decoded.contains("&#123"))
    #expect(decoded.contains("’"))
  }
}
