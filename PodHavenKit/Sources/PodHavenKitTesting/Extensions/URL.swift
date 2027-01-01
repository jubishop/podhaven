// Copyright Justin Bishop, 2025

public import Foundation
import PodHavenKit

extension URL {
  public static func valid() -> URL {
    valid("https://www.valid.com/\(String.random())")
  }

  public static func valid(_ string: String, file: String = #fileID, line: UInt = #line) -> URL {
    guard let url = URL(string: string)
    else { Assert.fatal("Not a URL: \(string)", file: file, line: line) }
    return url
  }

  public static func response(
    _ url: URL,
    statusCode: Int = 200,
    headerFields: [String: String] = [:]
  ) -> HTTPURLResponse {
    guard
      let response = HTTPURLResponse(
        url: url,
        statusCode: statusCode,
        httpVersion: nil,
        headerFields: headerFields
      )
    else { Assert.fatal("No response with status \(statusCode) for \(url)") }
    return response
  }
}
