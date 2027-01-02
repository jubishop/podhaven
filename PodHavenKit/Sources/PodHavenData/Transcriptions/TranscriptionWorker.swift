// Copyright Justin Bishop, 2026

public import FactoryKit
import Foundation
import Logging
import PodHavenKit
public import Tagged

// MARK: - Container

extension Container {
  // Returns the file of an episode's audio, downloading it if need be, or nil when it can't. The app
  // has its cache manager answer, and registers that as it starts, before anything can transcribe.
  public var episodeAudio: Factory<@Sendable (Episode.ID) async throws -> CachedURL?> {
    Factory(self) { Assert.fatal("The app has registered no source of episode audio") }
  }

  var transcriptionWorker: Factory<TranscriptionWorker> {
    Factory(self) { TranscriptionWorker() }
  }
}

// MARK: - TranscriptionWorker

// Transcribes one queued episode. `TranscriptionProcessor` decides when it runs and interrupts it.
struct TranscriptionWorker: Sendable {
  @DynamicInjected(\.continuousClockNow) private var continuousClockNow
  @DynamicInjected(\.episodeAudio) private var episodeAudio
  @DynamicInjected(\.publisherTranscriptImporter) private var publisherTranscriptImporter
  @DynamicInjected(\.repo) private var repo
  @DynamicInjected(\.transcriber) private var transcriber
  @DynamicInjected(\.transcriptionQueue) private var transcriptionQueue

  private static let log = Log.as(LogSubsystem.Transcription.processor)

  fileprivate init() {}

  func process(
    _ work: TranscriptionWork,
    logContext: TranscriptionLogContext
  ) async throws {
    let episodeID = work.episodeID
    guard let episode = try await repo.episode(episodeID) else {
      try await removeQueuedEpisode(
        work,
        operation: .missingEpisode
      )
      Self.log.warning("Removed missing \(episodeID) from transcription queue")
      return
    }

    if work.mode == .publisherPreferred, episode.hasTranscript {
      try await repo.deleteTranscriptionCheckpoint(for: episodeID)
      try await removeQueuedEpisode(
        work,
        operation: .alreadyTranscribed
      )
      Self.log.debug("Removed already-transcribed \(episodeID) from transcription queue")
      return
    }
    if work.mode == .onDeviceReplacement,
      episode.hasTranscript,
      episode.publisherTranscriptSource == nil
    {
      try await repo.deleteTranscriptionCheckpoint(for: episodeID)
      guard
        try await transcriptionQueue.reconcilePublisherReplacement(work)
      else { throw TranscriptionWorkModeChanged() }
      Self.log.debug("Removed obsolete replacement work for \(episodeID)")
      return
    }

    if work.mode == .publisherPreferred,
      try await publisherTranscriptImporter.importAndStoreIfReferencesCurrent(
        for: episode,
        in: repo
      )
    {
      try await removeQueuedEpisode(
        work,
        operation: .publisherTranscript
      )
      Self.log.info("Stored publisher transcript for queued episode \(episodeID)")
      return
    }

    let locale = TranscriptionAvailability.locale
    guard await transcriber.supports(locale) else {
      throw TranscriptionError.localeNotSupported(locale)
    }
    try Task.checkCancellation()

    let checkpoint: TranscriptionCheckpoint?
    do {
      checkpoint = try await repo.transcriptionCheckpoint(episodeID)
    } catch {
      Self.log.caughtError("Discarding unreadable transcription checkpoint for \(episodeID)", error)
      try await repo.deleteTranscriptionCheckpoint(for: episodeID)
      checkpoint = nil
    }

    let localeIdentifier = locale.identifier(.bcp47)
    let initialProgress: Double =
      if let checkpoint, checkpoint.locale == localeIdentifier { checkpoint.progress } else { 0 }
    transcriptionQueue.setProgress(initialProgress, for: episodeID)
    let checkpointState = checkpoint == nil ? "absent" : "present"
    Self.log.info(
      """
      transcriptionTelemetry event=checkpointLoaded \(logContext.fields) \
      checkpointState=\(checkpointState) progress=\(initialProgress) \
      committedAudioSeconds=\(checkpoint?.audioTime ?? 0) \
      checkpointSegments=\(checkpoint?.segments.count ?? 0)
      """
    )

    guard let cachedURL = try await episodeAudio(episodeID) else {
      throw TranscriptionError.audioUnavailable(episodeID)
    }
    Self.log.debug(
      """
      transcriptionTelemetry event=audioReady \(logContext.fields) \
      file=\(cachedURL.rawValue.lastPathComponent)
      """
    )

    let queue = transcriptionQueue
    let repo = repo
    let clockNow = continuousClockNow
    let segments = try await transcriber.transcribe(
      fileURL: cachedURL.rawValue,
      locale: locale,
      logContext: logContext,
      checkpoint: checkpoint,
      onProgress: { queue.setProgress($0, for: episodeID) },
      onCheckpoint: { checkpoint in
        let writeStartedAt = clockNow()
        try await repo.saveTranscriptionCheckpoint(checkpoint, for: episodeID)
        queue.setProgress(checkpoint.progress, for: episodeID)
        Self.log.debug(
          """
          transcriptionTelemetry event=checkpointPersisted \(logContext.fields) \
          committedAudioSeconds=\(checkpoint.audioTime) \
          durationSeconds=\(checkpoint.duration) progress=\(checkpoint.progress) \
          segments=\(checkpoint.segments.count) \
          writeWallSeconds=\((clockNow() - writeStartedAt).asTimeInterval)
          """
        )
      }
    )
    let transcript = Transcript(
      segments: segments,
      locale: localeIdentifier,
      createdAt: Date()
    )
    try Task.checkCancellation()
    let stored: Bool
    switch work.mode {
    case .publisherPreferred:
      stored = try await repo.storeTranscriptIfAbsent(
        episodeID,
        transcript: transcript,
        publisherSource: nil
      )
      if !stored {
        try await repo.deleteTranscriptionCheckpoint(for: episodeID)
      }
      try await removeQueuedEpisode(
        work,
        operation: .completedTranscription
      )
    case .onDeviceReplacement:
      switch try await repo.replacePublisherTranscript(
        episodeID,
        with: transcript
      ) {
      case .replaced:
        guard
          try await transcriptionQueue.reconcilePublisherReplacement(work)
        else {
          throw TranscriptionWorkModeChanged()
        }
        stored = true
      case .publisherTranscriptUnavailable:
        stored = try await repo.storeTranscriptIfAbsent(
          episodeID,
          transcript: transcript,
          publisherSource: nil
        )
        if !stored {
          try await repo.deleteTranscriptionCheckpoint(for: episodeID)
        }
        try await removeQueuedEpisode(
          work,
          operation: .completedTranscription
        )
      case .workModeChanged:
        throw TranscriptionWorkModeChanged()
      }
    }
    Self.log.info(
      """
      transcriptionTelemetry event=transcriptStored \(logContext.fields) \
      segments=\(segments.count) stored=\(stored)
      """
    )
  }

  private func removeQueuedEpisode(
    _ work: TranscriptionWork,
    operation: QueueRemovalOperation
  ) async throws {
    let removed: Bool
    do {
      removed = try await transcriptionQueue.remove(
        work.episodeID,
        ifMode: work.mode
      )
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      throw QueueMutationFailure(
        operation: operation,
        message: ErrorKit.message(for: error)
      )
    }
    guard removed else { throw TranscriptionWorkModeChanged() }
  }
}
