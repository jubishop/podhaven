// Copyright Justin Bishop, 2027

import FactoryKit
import PodHavenData
import SwiftUI

// What builds the app's views, which the package can't see.
extension SearchViewModel {
  func showManualFeedEntry() {
    let sheet = Container.shared.sheet()
    sheet(id: "manual-feed-entry") {
      ManualFeedEntryView(viewModel: ManualFeedEntryViewModel())
    }
  }
}
