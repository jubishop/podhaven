// Copyright Justin Bishop, 2026

import AVFoundation
import FactoryKit
import Foundation
import PodHavenData
import PodHavenKitTesting
import Testing

@testable import PodHaven

@Suite("of PlayBarViewModel tests", .container)
@MainActor final class PlayBarViewModelTests {
  @DynamicInjected(\.repo) private var repo
  @DynamicInjected(\.sharedState) private var sharedState
  @DynamicInjected(\.stateManager) private var stateManager
  @DynamicInjected(\.transcriptionQueue) private var transcriptionQueue
  @DynamicInjected(\.userSettings) private var userSettings

  private var viewModel = PlayBarViewModel()

  private func episodeOnDeck(currentTime: CMTime = .zero) async throws -> PodcastEpisode {
    let podcastEpisode = try await Create.podcastEpisode(
      try Create.unsavedEpisode(currentTime: currentTime)
    )
    stateManager.setOnDeck(podcastEpisode)
    return podcastEpisode
  }

  // MARK: - maxPlaybackTime

  @Test("maxPlaybackTime is zero when no episode is on deck")
  func maxPlaybackTimeZeroWithoutOnDeck() {
    #expect(sharedState.onDeck == nil)
    #expect(viewModel.maxPlaybackTime == 0)
  }

  @Test("maxPlaybackTime grows with forward playback and holds after seek-back")
  func maxPlaybackTimeTracksPeak() async throws {
    _ = try await episodeOnDeck()
    #expect(viewModel.maxPlaybackTime == 0)

    stateManager.setCurrentTime(CMTime.seconds(200))
    #expect(viewModel.maxPlaybackTime == 200)

    // Seek back — the in-memory peak stays.
    stateManager.setCurrentTime(CMTime.seconds(50))
    #expect(viewModel.maxPlaybackTime == 200)
  }

  @Test("maxPlaybackTime falls back to the scrubber when onDeck peak trails it")
  func maxPlaybackTimeFallsBackToSlider() async throws {
    _ = try await episodeOnDeck()
    // Simulate the race where currentTime just moved but the in-memory peak
    // hasn't caught up — the VM should never appear "behind" the scrubber.
    sharedState.$onDeck.update { onDeck in
      onDeck?.currentTime = CMTime.seconds(42)
      onDeck?.maxPlaybackTime = CMTime.seconds(10)
    }

    #expect(viewModel.sliderValue == 42)
    #expect(viewModel.maxPlaybackTime == 42)
  }

  @Test("maxPlaybackTime is hydrated from the DB when setOnDeck fires")
  func maxPlaybackTimeHydratedFromDB() async throws {
    let podcastEpisode = try await Create.podcastEpisode(
      try Create.unsavedEpisode()
    )

    // Persist a peak via the repo path (which also advances currentTime).
    try await repo.updateCurrentTime(podcastEpisode.id, currentTime: CMTime.seconds(180))
    let refreshed = try #require(try await repo.podcastEpisode(podcastEpisode.id))
    stateManager.setOnDeck(refreshed)

    #expect(sharedState.onDeck?.maxPlaybackTime == CMTime.seconds(180))
    #expect(viewModel.maxPlaybackTime == 180)
  }

  // MARK: - canJumpToMaxPlayback

  @Test("canJumpToMaxPlayback is false when there is no episode on deck")
  func canJumpFalseWithoutOnDeck() {
    #expect(sharedState.onDeck == nil)
    #expect(viewModel.canJumpToMaxPlayback == false)
  }

  @Test("canJumpToMaxPlayback is false when the scrubber sits at the peak")
  func canJumpFalseAtPeak() async throws {
    _ = try await episodeOnDeck()
    stateManager.setCurrentTime(CMTime.seconds(120))

    #expect(viewModel.sliderValue == 120)
    #expect(viewModel.maxPlaybackTime == 120)
    #expect(viewModel.canJumpToMaxPlayback == false)
  }

  @Test("canJumpToMaxPlayback is false when the gap is within the 20s threshold")
  func canJumpFalseBelowThreshold() async throws {
    _ = try await episodeOnDeck()

    stateManager.setCurrentTime(CMTime.seconds(200))
    // Seek back by exactly 20s — boundary condition, should not jump.
    stateManager.setCurrentTime(CMTime.seconds(180))
    #expect(viewModel.canJumpToMaxPlayback == false)

    // Seek back a little more but still under the threshold.
    stateManager.setCurrentTime(CMTime.seconds(185))
    #expect(viewModel.canJumpToMaxPlayback == false)
  }

  @Test("canJumpToMaxPlayback is true when the peak is more than 20s ahead")
  func canJumpTrueAboveThreshold() async throws {
    _ = try await episodeOnDeck()

    stateManager.setCurrentTime(CMTime.seconds(300))
    stateManager.setCurrentTime(CMTime.seconds(100))

    #expect(viewModel.canJumpToMaxPlayback == true)
    #expect(viewModel.maxPlaybackTime == 300)
  }

  // MARK: - Transcription

  @Test("observes the on-deck transcript and enables expansion")
  func observesTranscriptForExpansion() async throws {
    let episode = try await Create.podcastEpisode()
    let transcript = Transcript(
      segments: [TranscriptSegment(start: 0, end: 2, text: "Follow along")],
      locale: "en-US",
      createdAt: Date()
    )
    try await repo.updateTranscript(episode.id, transcript: transcript.jsonString())
    let transcribedEpisode = try #require(try await repo.podcastEpisode(episode.id))
    stateManager.setOnDeck(transcribedEpisode)

    let observationTask = Task {
      await viewModel.observeTranscript()
    }
    defer { observationTask.cancel() }

    try await Wait.until(
      { @MainActor in self.viewModel.transcript == transcript },
      { @MainActor in "Expected the play bar to load the on-deck transcript" }
    )
    #expect(viewModel.canExpandTranscript)
  }

  @Test("an undecodable on-deck transcript shows none until a valid one replaces it")
  func undecodableTranscriptShowsNone() async throws {
    let episode = try await Create.podcastEpisode()
    let first = Transcript(
      segments: [TranscriptSegment(start: 0, end: 2, text: "First")],
      locale: "en-US",
      createdAt: Date(timeIntervalSince1970: 0)
    )
    try await repo.updateTranscript(episode.id, transcript: first.jsonString())
    let transcribedEpisode = try #require(try await repo.podcastEpisode(episode.id))
    stateManager.setOnDeck(transcribedEpisode)

    let observationTask = Task {
      await viewModel.observeTranscript()
    }
    defer { observationTask.cancel() }
    try await Wait.until(
      { @MainActor in self.viewModel.transcript == first },
      { @MainActor in "Expected the play bar to load the on-deck transcript" }
    )

    try await repo.updateTranscript(episode.id, transcript: "not-json")
    try await Wait.until(
      { @MainActor in self.viewModel.transcript == nil },
      { @MainActor in "Expected no transcript for an undecodable one" }
    )
    #expect(!viewModel.canExpandTranscript)

    let replacement = Transcript(
      segments: [TranscriptSegment(start: 0, end: 2, text: "Replacement")],
      locale: "en-US",
      createdAt: Date(timeIntervalSince1970: 1)
    )
    try await repo.updateTranscript(episode.id, transcript: replacement.jsonString())
    try await Wait.until(
      { @MainActor in self.viewModel.transcript == replacement },
      { @MainActor in "Expected a valid transcript to replace the undecodable one" }
    )
  }

  @Test("transcription status resumes and pauses retained progress")
  func transcriptionStatusResumesAndPausesRetainedProgress() async throws {
    await TranscriptionHelpers.prepareAvailability()
    let episode = try await episodeOnDeck()
    let checkpoint = TranscriptionCheckpoint(
      segments: [TranscriptSegment(start: 0, end: 30, text: "partial")],
      audioTime: 30,
      duration: 60,
      locale: "en-US",
      audioSHA256: FakeAudioFileHasher.defaultSHA256
    )
    try await repo.saveTranscriptionCheckpoint(checkpoint, for: episode.id)
    let observationTask = Task {
      await viewModel.observeTranscriptionCheckpoint()
    }
    defer { observationTask.cancel() }

    try await Wait.until(
      { @MainActor in self.viewModel.transcriptionStatus == .paused(0.5) },
      { @MainActor in "Expected retained progress to appear as paused in the play bar" }
    )

    viewModel.transcribe()
    let queuedEpisodeIDs = await TranscriptionHelpers.waitForQueuedEpisode(
      episode.id,
      in: transcriptionQueue
    )
    #expect(queuedEpisodeIDs.contains(episode.id))
    #expect(viewModel.transcriptionStatus.canPause)

    viewModel.pauseTranscription()
    try await Wait.until(
      { @MainActor in self.viewModel.transcriptionStatus == .paused(0.5) },
      { @MainActor in "Expected the play bar to return to retained paused progress" }
    )
  }

  @Test("play bar resumes publisher replacement progress in forced-local mode")
  func playBarResumesPublisherReplacementProgress() async throws {
    await TranscriptionHelpers.prepareAvailability()
    let episode = try await Create.podcastEpisode()
    let source = PublisherTranscriptReference(
      url: URL.valid("https://example.com/play-bar-replacement.vtt"),
      mimeType: "text/vtt",
      language: "en-US"
    )
    let transcript = Transcript(
      segments: [TranscriptSegment(start: 0, end: 1, text: "Publisher words")],
      locale: "en-US",
      createdAt: Date(timeIntervalSince1970: 0)
    )
    #expect(
      try await repo.storeTranscriptIfAbsent(
        episode.id,
        transcript: transcript,
        publisherSource: source
      )
    )
    let checkpoint = TranscriptionCheckpoint(
      segments: [TranscriptSegment(start: 0, end: 30, text: "partial")],
      audioTime: 30,
      duration: 60,
      locale: "en-US",
      audioSHA256: FakeAudioFileHasher.defaultSHA256
    )
    try await repo.saveTranscriptionCheckpoint(checkpoint, for: episode.id)
    let loaded = try #require(try await repo.podcastEpisode(episode.id))
    stateManager.setOnDeck(loaded)
    let observationTask = Task {
      await viewModel.observeTranscriptionCheckpoint()
    }
    defer { observationTask.cancel() }

    try await Wait.until(
      { @MainActor in self.viewModel.transcriptionStatus == .paused(0.5) },
      { @MainActor in "Expected publisher replacement progress in the play bar" }
    )

    viewModel.transcribe()
    let queuedEpisodeIDs = await TranscriptionHelpers.waitForQueuedEpisode(
      episode.id,
      in: transcriptionQueue
    )

    #expect(queuedEpisodeIDs.contains(episode.id))
    #expect(transcriptionQueue.work(for: episode.id)?.mode == .onDeviceReplacement)
    #expect(try await repo.transcriptionCheckpoint(episode.id) == checkpoint)
  }

  @Test("play bar actions use the container that created the play bar")
  func actionsUseOriginatingContainer() async throws {
    await TranscriptionHelpers.prepareAvailability()
    let episode = try await episodeOnDeck()
    let foreignContainer = Container()
    let foreignQueue = Container.$shared.withValue(foreignContainer) {
      let queue = foreignContainer.transcriptionQueue()
      viewModel.transcribe()
      return queue
    }

    let queuedEpisodeIDs = await TranscriptionHelpers.waitForQueuedEpisode(
      episode.id,
      in: transcriptionQueue
    )
    #expect(queuedEpisodeIDs.contains(episode.id))
    await foreignQueue.waitUntilLoaded()
    #expect(foreignQueue.status(for: episode.id, hasTranscript: false) == .none)
  }

  // MARK: - undoSeekDirection

  // Drags the slider the way the progress bar does. The player reports the new
  // position only after the seek lands, so the on-deck time still reads `start`
  // when the drag ends.
  private func scrub(from start: Double, to end: Double) async throws {
    userSettings.$enableUndoSeek.new(true)
    _ = try await episodeOnDeck(currentTime: CMTime.seconds(start))
    viewModel.isDragging = true
    viewModel.sliderValue = end
    viewModel.isDragging = false
  }

  @Test("undoSeekDirection is nil by default")
  func undoDirectionNilByDefault() {
    #expect(viewModel.undoSeekDirection == nil)
  }

  @Test("scrubbing forward sets undoSeekDirection to .backward")
  func undoDirectionBackwardAfterForwardScrub() async throws {
    try await scrub(from: 100, to: 200)
    #expect(viewModel.undoSeekDirection == .backward)
  }

  @Test("scrubbing backward sets undoSeekDirection to .forward")
  func undoDirectionForwardAfterBackwardScrub() async throws {
    try await scrub(from: 200, to: 50)
    #expect(viewModel.undoSeekDirection == .forward)
  }

  @Test("undoSeek clears undoSeekDirection")
  func undoSeekClearsDirection() async throws {
    try await scrub(from: 100, to: 300)
    #expect(viewModel.undoSeekDirection == .backward)

    viewModel.undoSeek()
    #expect(viewModel.undoSeekDirection == nil)
  }

  @Test("undoSeekDirection stays nil when the scrub lands at the original position")
  func undoDirectionNilWhenScrubIsNoOp() async throws {
    try await scrub(from: 100, to: 100)
    #expect(viewModel.undoSeekDirection == nil)
  }

  @Test("undoSeekDirection stays nil when the setting is disabled")
  func undoDirectionNilWhenDisabled() async throws {
    userSettings.$enableUndoSeek.new(false)
    _ = try await episodeOnDeck(currentTime: CMTime.seconds(100))
    viewModel.isDragging = true
    viewModel.sliderValue = 250
    viewModel.isDragging = false

    #expect(viewModel.undoSeekDirection == nil)
  }

  @Test("a jump the user didn't make, such as a shortened silence, offers no Undo")
  func undoDirectionNilAfterAutomaticJump() async throws {
    userSettings.$enableUndoSeek.new(true)
    _ = try await episodeOnDeck(currentTime: CMTime.seconds(6.5))
    stateManager.setCurrentTime(CMTime.seconds(17.7))

    #expect(viewModel.undoSeekDirection == nil)
  }

  // MARK: - Silence

  @Test("selecting either player control leaves the other preference inherited")
  func independentInheritance() async throws {
    let episode = try await Create.podcastEpisode()
    sharedState.$onDeck.new(OnDeck(from: episode))
    sharedState.currentEpisodeID = episode.id
    viewModel.selectSilenceMode(.balanced)
    userSettings.$quietAudioProtection.new(.low)
    #expect(viewModel.quietAudioProtection == .low)
    #expect(viewModel.silenceMode == .balanced)
    sharedState.$silenceOverride.new(nil)
    viewModel.selectQuietAudioProtection(.medium)
    userSettings.$silenceMode.new(.aggressive)
    userSettings.$quietAudioProtection.new(.high)
    #expect(viewModel.silenceMode == .aggressive)
    #expect(viewModel.quietAudioProtection == .medium)
    #expect(userSettings.quietAudioProtection == .high)
    #expect(
      try await repo.podcastEpisode(episode.id)?.podcast.quietAudioProtection
        == nil
    )
    sharedState.$quietAudioProtectionOverride.new(nil)
    var preferences = episode.podcast.settings
    preferences.quietAudioProtection = .low
    preferences.silenceMode = .gentle
    try await repo.updatePodcastSettings(episode.podcast.id, preferences)
    sharedState.$onDeck.new(
      OnDeck(from: try #require(try await repo.podcastEpisode(episode.id)))
    )
    #expect(viewModel.quietAudioProtection == .low)
    #expect(viewModel.silenceMode == .gentle)
  }
}
