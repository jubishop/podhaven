// Copyright Justin Bishop, 2026

import FactoryKit
import Foundation
import PodHavenData
import PodHavenKitTesting
import Tagged
import Testing

@testable import PodHaven

@Suite("of publisher transcript tests", .container)
struct PublisherTranscriptTests {
  @DynamicInjected(\.publisherTranscriptImporter) private var importer
  @DynamicInjected(\.fakePublisherTranscriptSession) private var session

  @Test("real referenced WebVTT preserves timing and strips voice tags")
  func realWebVTTParsesTimedVisibleText() throws {
    let data = TestBundle.loadAsset(
      named: "stuff_you_should_know_transcript",
      in: .webVTT
    )

    let segments = try PublisherTranscriptParser.parse(data, as: .webVTT)

    #expect(segments.count == 775)
    #expect(
      segments.first
        == TranscriptSegment(
          start: 1.48,
          end: 4.96,
          text: "Welcome to Stuff you should know, a production of iHeartRadio."
        )
    )
    #expect(!segments.contains { $0.text.contains("<v ") })
  }

  @Test("timed JSON is preferred and ignores speaker fields")
  func prefersTimedJSON() async throws {
    let json = reference("preferred.json", type: "application/json", language: "en-US")
    let webVTT = reference("fallback.vtt", type: "text/vtt")
    let subRip = reference("fallback.srt", type: "application/srt")
    await session.respond(
      to: json.url,
      data: Data(
        """
        {
          "version": "1.0.0",
          "segments": [
            {
              "speaker": "Host",
              "startTime": 1.25,
              "endTime": 2.75,
              "body": "JSON words"
            }
          ]
        }
        """
        .utf8
      )
    )
    await session.respond(
      to: webVTT.url,
      data: Data("WEBVTT\n\n00:00:01.000 --> 00:00:02.000\nVTT words".utf8)
    )
    await session.respond(
      to: subRip.url,
      data: Data("1\n00:00:01,000 --> 00:00:02,000\nSRT words".utf8)
    )

    let imported = try #require(
      try await importer.importTranscript(from: [subRip, webVTT, json])
    )

    #expect(imported.source == json)
    #expect(imported.transcript.locale == "en-US")
    #expect(
      imported.transcript.segments
        == [TranscriptSegment(start: 1.25, end: 2.75, text: "JSON words")]
    )
    #expect(await session.requests == [json.url])
  }

  @Test("the podcast language is preferred before transcript format")
  func prefersPodcastLanguageBeforeFormat() async throws {
    let feedURL = FeedURL(URL.valid("https://example.com/multilingual-feed.rss"))
    let spanishJSON = reference("spanish.json", type: "application/json", language: "es")
    let englishWebVTT = reference("english.vtt", type: "text/vtt", language: "en")
    let data = Data(
      """
      <?xml version="1.0" encoding="UTF-8"?>
      <rss xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd"
           xmlns:podcast="https://podcastindex.org/namespace/1.0"
           version="2.0">
        <channel>
          <title>Multilingual Feed</title>
          <description>English podcast with translated transcripts.</description>
          <language>en-US</language>
          <link>https://example.com/podcast</link>
          <itunes:image href="https://example.com/podcast.jpg" />
          <item>
            <title>Episode</title>
            <guid>multilingual-episode</guid>
            <enclosure url="https://example.com/episode.mp3" type="audio/mpeg" />
            <podcast:transcript url="\(spanishJSON.url)" type="application/json" language="es" />
            <podcast:transcript url="\(englishWebVTT.url)" type="text/vtt" language="en" />
          </item>
        </channel>
      </rss>
      """
      .utf8
    )
    await session.respond(
      to: spanishJSON.url,
      data: Data(
        #"{"segments":[{"startTime":0,"endTime":1,"body":"Palabras"}]}"#.utf8
      )
    )
    await session.respond(
      to: englishWebVTT.url,
      data: Data("WEBVTT\n\n00:00:00.000 --> 00:00:01.000\nEnglish words".utf8)
    )
    let feed = try await PodcastFeed.parse(data, from: feedURL)
    let episode = try #require(feed.toUnsavedEpisodes().first)

    let imported = try #require(
      try await importer.importTranscript(from: episode.publisherTranscriptReferences)
    )

    #expect(imported.source == englishWebVTT)
    #expect(imported.transcript.segments.map(\.text) == ["English words"])
    #expect(await session.requests == [englishWebVTT.url])
  }

  @Test("WebVTT is preferred over SubRip")
  func prefersWebVTTOverSubRip() async throws {
    let subRip = reference("fallback.srt", type: "application/x-subrip")
    let webVTT = reference("preferred.vtt", type: "text/vtt")
    await session.respond(
      to: subRip.url,
      data: Data("1\n00:00:01,000 --> 00:00:02,000\nSRT words".utf8)
    )
    await session.respond(
      to: webVTT.url,
      data: Data(
        "WEBVTT\n\n00:00:03.000 --> 00:00:04.000\n<v Narrator>VTT words".utf8
      )
    )

    let imported = try #require(
      try await importer.importTranscript(from: [subRip, webVTT])
    )

    #expect(imported.source == webVTT)
    #expect(
      imported.transcript.segments
        == [TranscriptSegment(start: 3, end: 4, text: "VTT words")]
    )
    #expect(await session.requests == [webVTT.url])
  }

  @Test("malformed and unavailable preferred formats fall back to SubRip")
  func fallsBackThroughSupportedCandidates() async throws {
    let json = reference("malformed.json", type: "application/json")
    let webVTT = reference("unavailable.vtt", type: "text/vtt")
    let subRip = reference("working.srt", type: "application/srt", language: "en")
    await session.respond(
      to: json.url,
      data: Data(#"{"segments":[{"body":"missing times"}]}"#.utf8)
    )
    await session.respond(to: webVTT.url, error: URLError(.notConnectedToInternet))
    await session.respond(
      to: subRip.url,
      data: Data(
        """
        1
        00:00:05,250 --> 00:00:07,500
        First line
        second line
        """
        .utf8
      )
    )

    let imported = try #require(
      try await importer.importTranscript(from: [subRip, webVTT, json])
    )

    #expect(imported.source == subRip)
    #expect(
      imported.transcript.segments
        == [TranscriptSegment(start: 5.25, end: 7.5, text: "First line\nsecond line")]
    )
    #expect(await session.requests == [json.url, webVTT.url, subRip.url])
  }

  @Test("a transcript over the download limit fails without a retry")
  func oversizedTranscriptFailsTerminally() async throws {
    let webVTT = reference("oversized.vtt", type: "text/vtt")
    let transcript = """
      WEBVTT

      00:00:01.000 --> 00:00:02.000
      Words

      """
    let padding = String(repeating: " ", count: PublisherTranscriptImporter.downloadByteLimit)
    await session.respond(to: webVTT.url, data: Data((transcript + padding).utf8))

    let outcome = try await importer.attemptImport(from: [webVTT])

    guard case .terminalFailure = outcome else {
      Issue.record("Expected a terminal failure, got \(outcome)")
      return
    }
  }

  @Test("untimed transcript resources are ignored without fetching")
  func ignoresUntimedResources() async throws {
    let plain = reference("transcript.txt", type: "text/plain")
    let html = reference("transcript.html", type: "text/html")

    let imported = try await importer.importTranscript(from: [plain, html])

    #expect(imported == nil)
    #expect(await session.requests.isEmpty)
  }

  private func reference(
    _ name: String,
    type: String,
    language: String? = nil
  ) -> PublisherTranscriptReference {
    PublisherTranscriptReference(
      url: URL.valid("https://example.com/\(name)"),
      mimeType: type,
      language: language
    )
  }
}
