// Copyright Justin Bishop, 2026

package import FactoryKit
public import Foundation
import ImageIO
import Logging
public import Observation
public import PhotosUI
import PodHavenKit
package import Sentry
public import SwiftUI
import UniformTypeIdentifiers

public protocol FeedbackPhotoLoading: Sendable {
  func loadFeedbackPhotoData() async throws -> Data?
}

extension PhotosPickerItem: FeedbackPhotoLoading {
  public func loadFeedbackPhotoData() async throws -> Data? {
    try await loadTransferable(type: Data.self)
  }
}

private enum FeedbackPhotoPreparationState: Equatable, Sendable {
  case empty
  case preparing
  case prepared(failedCount: Int)
}

public enum FeedbackSubmissionResult: Equatable, Sendable {
  case queued
  case unavailable

  package var alertTitle: String {
    switch self {
    case .queued:
      "Feedback Queued"
    case .unavailable:
      "Feedback Unavailable"
    }
  }

  package var alertMessage: String {
    switch self {
    case .queued:
      "Thanks. PodHaven accepted your feedback for delivery."
    case .unavailable:
      "PodHaven couldn't queue your feedback. Your draft is still here. Please try again."
    }
  }

  public var dismissesForm: Bool {
    self == .queued
  }
}

private enum FeedbackSubmissionState: Equatable, Sendable {
  case ready
  case submitting
  case queued
}

extension Container {
  package var submitSentryFeedback: Factory<(SentryFeedback) -> FeedbackSubmissionResult> {
    Factory(self) {
      { feedback in
        guard SentrySDK.isEnabled else { return .unavailable }
        SentrySDK.capture(feedback: feedback)
        return .queued
      }
    }
    .scope(.cached)
  }
}

@Observable @MainActor public final class FeedbackFormViewModel {
  @ObservationIgnored @DynamicInjected(\.alert) private var alert
  @ObservationIgnored @DynamicInjected(\.submitSentryFeedback) private var submitSentryFeedback
  @ObservationIgnored private var photoLoadingTask: Task<Void, Never>?

  public var message = ""
  public var name = ""
  public var email = ""
  public let photoData = Broadcast<[Data]>([])
  private var photoPreparationState = FeedbackPhotoPreparationState.empty
  private var submissionState = FeedbackSubmissionState.ready

  nonisolated private static let log = Log.as(LogSubsystem.SettingsView.feedback)
  nonisolated public static let maximumPhotoCount = 5
  nonisolated private static let maximumTotalPhotoBytes = 8_000_000

  public init() {}

  public var isPreparingPhotos: Bool {
    photoPreparationState == .preparing
  }

  public var photoPreparationFailureCount: Int {
    guard case .prepared(let failedCount) = photoPreparationState else { return 0 }
    return failedCount
  }

  public var canSend: Bool {
    !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      && !isPreparingPhotos
      && submissionState == .ready
  }

  public func selectedPhotosChanged<Photo: FeedbackPhotoLoading>(_ newItems: [Photo]) {
    photoLoadingTask?.cancel()
    let items = Array(newItems.prefix(Self.maximumPhotoCount))
    guard !items.isEmpty else {
      photoLoadingTask = nil
      photoData.new([])
      photoPreparationState = .empty
      return
    }

    photoPreparationState = .preparing
    photoLoadingTask = Task { [weak self, items] in
      guard let self else { return }
      var preparedPhotos: [Data] = []
      var failedCount = 0
      var remainingPhotoBytes = Self.maximumTotalPhotoBytes
      for (index, item) in items.enumerated() {
        guard !Task.isCancelled else { return }
        do {
          guard let sourceData = try await item.loadFeedbackPhotoData() else {
            Self.log.error("Selected photo did not provide image data")
            failedCount += 1
            continue
          }
          guard !Task.isCancelled else { return }
          let remainingPhotoCount = items.count - index
          let maximumByteCount = remainingPhotoBytes / remainingPhotoCount
          let preparedData = await Self.preparePhotoData(
            sourceData,
            maximumByteCount: maximumByteCount
          )
          guard !Task.isCancelled else { return }
          guard let preparedData else {
            Self.log.error(
              "Failed to prepare selected photo within \(maximumByteCount) byte budget"
            )
            failedCount += 1
            continue
          }
          preparedPhotos.append(preparedData)
          remainingPhotoBytes -= preparedData.count
        } catch {
          guard !Task.isCancelled else { return }
          Self.log.caughtError("Failed to load selected photo", error)
          failedCount += 1
        }
      }
      guard !Task.isCancelled else { return }
      self.photoData.new(preparedPhotos)
      self.photoPreparationState = .prepared(failedCount: failedCount)
      self.photoLoadingTask = nil
    }
  }

  public func removePhotos() {
    photoLoadingTask?.cancel()
    photoLoadingTask = nil
    photoData.new([])
    photoPreparationState = .empty
  }

  public func sendFeedback() -> FeedbackSubmissionResult? {
    guard submissionState == .ready else { return nil }
    submissionState = .submitting

    var attachments: [Attachment] = [
      Attachment(path: AppInfo.logFileURL.path, filename: "log.ndjson"),
      Attachment(path: WidgetInfo.logFileURL.path, filename: "widget-log.ndjson"),
    ]
    attachments.append(contentsOf: ProblemReports.recentLogAttachments)

    for (index, data) in photoData.value.prefix(Self.maximumPhotoCount).enumerated() {
      let filename = index == 0 ? "screenshot.jpg" : "screenshot-\(index + 1).jpg"
      attachments.append(
        Attachment(data: data, filename: filename, contentType: "image/jpeg")
      )
    }

    FileLogHandler.flush()
    let result = submitSentryFeedback(
      SentryFeedback(
        message: message,
        name: name.isEmpty ? nil : name,
        email: email.isEmpty ? nil : email,
        source: .custom,
        attachments: attachments
      )
    )
    switch result {
    case .queued:
      submissionState = .queued
    case .unavailable:
      submissionState = .ready
      Self.log.error("Feedback submission unavailable because the Sentry SDK is disabled")
    }
    alert(title: result.alertTitle, result.alertMessage)
    return result
  }

  @concurrent private static func preparePhotoData(
    _ data: Data,
    maximumByteCount: Int
  ) async -> Data? {
    guard
      let source = CGImageSourceCreateWithData(
        data as CFData,
        [kCGImageSourceShouldCache: false] as CFDictionary
      )
    else {
      return nil
    }

    let encodingCandidates = [
      (maximumPixelDimension: 3072, compressionQuality: 0.9),
      (maximumPixelDimension: 2560, compressionQuality: 0.82),
      (maximumPixelDimension: 2048, compressionQuality: 0.75),
      (maximumPixelDimension: 1600, compressionQuality: 0.68),
      (maximumPixelDimension: 1280, compressionQuality: 0.6),
      (maximumPixelDimension: 1024, compressionQuality: 0.5),
    ]
    for candidate in encodingCandidates {
      guard !Task.isCancelled else { return nil }
      guard
        let image = CGImageSourceCreateThumbnailAtIndex(
          source,
          0,
          [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: candidate.maximumPixelDimension,
          ] as CFDictionary
        )
      else {
        return nil
      }

      let output = NSMutableData()
      guard
        let destination = CGImageDestinationCreateWithData(
          output,
          UTType.jpeg.identifier as CFString,
          1,
          nil
        )
      else {
        return nil
      }
      CGImageDestinationAddImage(
        destination,
        image,
        [
          kCGImageDestinationLossyCompressionQuality: candidate.compressionQuality
        ] as CFDictionary
      )
      guard CGImageDestinationFinalize(destination) else { return nil }
      let preparedData = output as Data
      if preparedData.count <= maximumByteCount { return preparedData }
    }
    return nil
  }
}
