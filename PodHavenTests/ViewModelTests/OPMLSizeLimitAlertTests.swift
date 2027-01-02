// Copyright Justin Bishop, 2027

import FactoryKit
import Foundation
import PodHavenData
import PodHavenKit
import PodHavenKitTesting
import Testing

@testable import PodHaven

@Suite("of the alert for an OPML file over the size limit", .container)
@MainActor struct OPMLSizeLimitAlertTests {
  @Test("the alert names the file and the limit")
  func alertNamesFileAndLimit() async throws {
    let url = URL(filePath: "/private/var/mobile/Containers/Shared/AppGroup/Subscriptions.opml")
    try await Container.shared.fakeFileManager()
      .writeData(Data(count: ShareExtensionContract.opmlByteLimit + 1), to: url)

    await Container.shared.opmlViewModel().importOPMLFromURL(url: url)
    let answered = try await answerAlert("Ok")

    #expect(answered.title == "Error")
    #expect(
      answered.message
        == "“Subscriptions.opml” is larger than 4 MB, the largest OPML file PodHaven can import."
    )
  }
}
