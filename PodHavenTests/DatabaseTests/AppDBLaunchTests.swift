// Copyright Justin Bishop, 2027

import FactoryKit
import Foundation
import GRDB
import PodHavenData
import PodHavenKit
import PodHavenKitTesting
import Testing

@testable import PodHaven

@Suite("of the app's part in launching its database", .container, .timeLimit(.minutes(5)))
struct AppDBLaunchTests {
  @Test("a commit's Siri catalog publication keeps the app running in the background")
  func backgroundPublication() async throws {
    let application = Container.shared.fakeApplication()
    let appDB = Container.shared.appDB()
    let file = Container.shared.siriCatalogFile()
    appDB.startSiriCatalog(file)
    try await appDB.siriCatalogPublished()
    let launched = await application.taskIdentifiers(named: "siriCatalogPublication")

    // A synchronous write lets the publication task inherit the test's application.
    let insert: () throws -> Void = {
      try appDB.unsafeTestDB.write { db in
        try Create.unsavedPodcast(title: "Show").insert(db)
      }
    }
    try insert()
    try await appDB.siriCatalogPublished()

    #expect(try await file.read().podcasts.map(\.title) == ["Show"])
    let tasks = await application.taskIdentifiers(named: "siriCatalogPublication")
    #expect(tasks.count == launched.count + 1)
    for task in tasks {
      #expect(await !application.hasActiveTask(identifier: task))
    }
  }
}
