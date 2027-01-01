// Copyright Justin Bishop, 2026

import CarPlay
import FactoryKit
import PodHavenKit
import SwiftUI

@MainActor
enum CarPlayRootTemplate {
  enum State {
    case ready
    case unavailable
  }

  enum Tab: String, CaseIterable {
    case upNext = "Up Next"
    case episodes = "Episodes"
    case podcasts = "Podcasts"

    var icon: AppIcon {
      switch self {
      case .upNext: .upNext
      case .episodes: .episodes
      case .podcasts: .podcasts
      }
    }

    var placeholder: String {
      switch self {
      case .upNext: "Your queue will appear here."
      case .episodes: "Your episodes will appear here."
      case .podcasts: "Your podcasts will appear here."
      }
    }
  }

  static func make(state: State, retry: @escaping @MainActor () -> Void) -> CPTabBarTemplate {
    let tabs = Tab.allCases.map { tab in
      let sections: [CPListSection]
      switch state {
      case .ready:
        sections = []
      case .unavailable:
        let item = CPListItem(text: "Retry", detailText: "Couldn't load CarPlay.")
        item.handler = { _, completion in
          completion()
          retry()
        }
        sections = [CPListSection(items: [item])]
      }
      let list = CPListTemplate(title: tab.rawValue, sections: sections)
      if state == .ready, tab == .upNext, Container.shared.siriAuthorized()() {
        list.assistantCellConfiguration = CPAssistantCellConfiguration(
          position: .top,
          visibility: .always,
          assistantAction: .playMedia
        )
      }
      list.tabTitle = tab.rawValue
      list.tabImage = UIImage(systemName: tab.icon.systemImageName)
      list.emptyViewTitleVariants = [tab.rawValue]
      list.emptyViewSubtitleVariants = [tab.placeholder]
      return list
    }
    return CPTabBarTemplate(templates: tabs)
  }
}
