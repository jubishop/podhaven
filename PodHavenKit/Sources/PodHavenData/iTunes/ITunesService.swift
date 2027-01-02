// Copyright Justin Bishop, 2025

public import FactoryKit
import Foundation
import IdentifiedCollections
public import Tagged

extension Container {
  public var iTunesServiceSession: Factory<any DataFetchable> {
    Factory(self) {
      let configuration = URLSessionConfiguration.ephemeral
      configuration.allowsCellularAccess = true
      configuration.waitsForConnectivity = true
      let timeout = Double(10)
      configuration.timeoutIntervalForRequest = timeout
      configuration.timeoutIntervalForResource = timeout
      return URLSession(configuration: configuration)
    }
    .scope(.cached)
  }

  public var iTunesService: Factory<ITunesService> {
    Factory(self) { ITunesService(session: self.iTunesServiceSession()) }.scope(.cached)
  }
}

public struct ITunesService: Sendable {
  // MARK: - Initialization

  private let session: any DataFetchable

  fileprivate init(session: any DataFetchable) {
    self.session = session
  }

  // MARK: - Public API

  @concurrent public func searchedPodcasts(matching term: String, limit: Int) async throws
    -> [PodcastWithEpisodeMetadata<UnsavedPodcast>]
  {
    let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty
    else { return [] }

    let searchResult: ITunesEntityResults =
      (try decode(try await performRequest(ITunesURL.searchRequest(for: trimmed, limit: limit))))

    return searchResult.podcastsWithMetadata
  }

  @concurrent public func topPodcasts(genreID: Int? = nil, limit: Int) async throws
    -> [PodcastWithEpisodeMetadata<UnsavedPodcast>]
  {
    let topPodcastResult: ITunesTopPodcastsFeed =
      (try decode(
        try await performRequest(ITunesURL.topPodcastsRequest(genreID: genreID, limit: limit))
      ))

    return try await lookupPodcasts(podcastIDs: topPodcastResult.podcastIDs)
  }

  @concurrent public func lookupPodcasts(podcastIDs: [ITunesPodcastID]) async throws
    -> [PodcastWithEpisodeMetadata<UnsavedPodcast>]
  {
    let lookupResult: ITunesEntityResults = try decode(
      try await performRequest(
        ITunesURL.lookupRequest(podcastIDs: podcastIDs)
      )
    )

    return lookupResult.podcastsWithMetadata
  }

  // MARK: - Private Helpers

  private func performRequest(_ request: URLRequest) async throws -> Data {
    try await session.validatedData(for: request)
  }

  private func decode<T: Decodable>(_ data: Data) throws -> T {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return try decoder.decode(T.self, from: data)
  }
}
