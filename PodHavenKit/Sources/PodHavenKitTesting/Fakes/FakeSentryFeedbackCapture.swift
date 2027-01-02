// Copyright Justin Bishop, 2026

package import FactoryKit
package import Foundation
package import PodHavenData
import PodHavenKit
@_spi(Private) package import Sentry

extension Container {
  package var fakeSentryFeedbackCapture: Factory<FakeSentryFeedbackCapture> {
    Factory(self) { FakeSentryFeedbackCapture() }.scope(.cached)
  }
}

package final class FakeSentryFeedbackCapture {
  private let capturedFeedbacks = ThreadSafe<[CapturedSentryFeedback]>([])
  private let submissionResult = ThreadSafe<FeedbackSubmissionResult>(.queued)

  package var feedbacks: [CapturedSentryFeedback] {
    capturedFeedbacks()
  }

  package func submit(_ feedback: SentryFeedback) -> FeedbackSubmissionResult {
    let result = submissionResult()
    guard result == .queued else { return result }
    let serialized = feedback.serialize()
    let capturedFeedback = CapturedSentryFeedback(
      message: serialized["message"] as? String,
      name: serialized["name"] as? String,
      email: serialized["contact_email"] as? String,
      source: serialized["source"] as? String,
      attachments: feedback.attachmentsForEnvelope()
        .map {
          CapturedSentryAttachment(
            filename: $0.filename,
            path: $0.path,
            contentType: $0.contentType,
            data: $0.data
          )
        }
    )
    capturedFeedbacks { $0.append(capturedFeedback) }
    return result
  }

  package func setSubmissionResult(_ result: FeedbackSubmissionResult) {
    submissionResult(result)
  }
}

package struct CapturedSentryFeedback: Sendable {
  package let message: String?
  package let name: String?
  package let email: String?
  package let source: String?
  package let attachments: [CapturedSentryAttachment]
}

package struct CapturedSentryAttachment: Sendable {
  package let filename: String
  package let path: String?
  package let contentType: String?
  package let data: Data?
}
