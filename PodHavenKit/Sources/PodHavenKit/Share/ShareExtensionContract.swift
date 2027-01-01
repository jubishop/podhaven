// Copyright Justin Bishop, 2026

public import Foundation

public enum ShareExtensionContract {
  public static let opmlByteLimit = 4 * 1024 * 1024
  public static let urlHost = "share"
  public static let urlQueryItemName = "url"
  public static let sharedFilePrefix = "shared_file_"

  public static func url(scheme: String, sharing url: URL) -> URL? {
    var components = URLComponents()
    components.scheme = scheme
    components.host = urlHost
    components.queryItems = [URLQueryItem(name: urlQueryItemName, value: url.absoluteString)]
    return components.url
  }

  public static func sharedFileName(pathExtension: String) -> String {
    "\(sharedFilePrefix)\(UUID().uuidString).\(pathExtension)"
  }
}
