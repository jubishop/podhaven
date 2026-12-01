// Copyright Justin Bishop, 2026

import Foundation

enum ShareExtensionContract {
  static let opmlByteLimit = 4 * 1024 * 1024
  static let urlHost = "share"
  static let urlQueryItemName = "url"
  static let sharedFilePrefix = "shared_file_"

  static func url(scheme: String, sharing url: URL) -> URL? {
    var components = URLComponents()
    components.scheme = scheme
    components.host = urlHost
    components.queryItems = [URLQueryItem(name: urlQueryItemName, value: url.absoluteString)]
    return components.url
  }

  static func sharedFileName(pathExtension: String) -> String {
    "\(sharedFilePrefix)\(UUID().uuidString).\(pathExtension)"
  }
}
