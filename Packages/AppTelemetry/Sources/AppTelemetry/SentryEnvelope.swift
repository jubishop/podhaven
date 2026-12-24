import Foundation

// The form in which Sentry stores and sends everything: a header line, then items, each a header line
// and a payload of the length that line gives.
enum SentryEnvelope {
  private struct ItemHeader: Decodable {
    let type: String
    let length: Int
  }

  // An envelope with only its feedback and the files someone attached to it, or nil when it has no
  // feedback. Sentry adds its counts of dropped reports to whatever goes next.
  static func feedback(in envelope: Data) -> Data? {
    let newline = UInt8(ascii: "\n")
    guard let end = envelope.firstIndex(of: newline) else { return nil }
    var kept = envelope[...end]
    var rest = envelope[(end + 1)...]
    var hasFeedback = false
    while let end = rest.firstIndex(of: newline) {
      // Sentry drops an envelope it can't read, too.
      guard let header = try? JSONDecoder().decode(ItemHeader.self, from: rest[..<end]) else {
        return nil
      }
      let payload = rest[(end + 1)...]
      guard (0...payload.count).contains(header.length) else { return nil }
      let next = payload.startIndex + header.length
      if ["feedback", "attachment"].contains(header.type) { kept += rest[..<next] + [newline] }
      if header.type == "feedback" { hasFeedback = true }
      rest = rest[next...].drop { $0 == newline }
    }
    return hasFeedback ? kept : nil
  }

  // The envelope a request carries. Sentry compresses it in gzip's form, whose 10-byte header and
  // 8-byte trailer Foundation doesn't read.
  static func sent(in request: URLRequest) -> Data? {
    guard let body = request.httpBody, body.count > 18 else { return nil }
    return try? (body.dropFirst(10).dropLast(8) as NSData).decompressed(using: .zlib) as Data
  }
}
