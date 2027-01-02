// Copyright Justin Bishop, 2026

import FactoryKit
import PodHavenData
import PodHavenKitTesting
import SwiftUI
import Testing
import UIKit

@testable import PodHaven

@Suite("of OPMLImportSheet tests", .container)
@MainActor struct OPMLImportSheetTests {
  @DynamicInjected(\.opmlViewModel) private var opmlViewModel

  @Test("large imports render a bounded number of rows in each section")
  func largeImportsRenderBoundedRows() async throws {
    let limit = OPMLImportSheetSection.maxVisibleRows
    let opmlFile = Create.opmlFile(waiting: limit * 3, finished: limit * 2, failed: limit / 2)

    let host = TestHostingController(
      rootView: VStack { OPMLImportSheet(viewModel: opmlViewModel, opmlFile: opmlFile) }
    )
    try await withHostedTestWindow(host) { _ in
      let list = try #require(
        Self.descendants(of: host.view).compactMap { $0 as? UICollectionView }.first
      )
      let rows = (0..<list.numberOfSections).map { list.numberOfItems(inSection: $0) }
      #expect(rows == [limit, limit / 2, limit])
    }
  }

  private static func descendants(of view: UIView) -> [UIView] {
    [view] + view.subviews.flatMap(descendants)
  }
}
