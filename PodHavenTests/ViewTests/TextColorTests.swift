// Copyright Justin Bishop, 2026

import FactoryKit
import PhotosUI
import PodHavenData
import PodHavenKit
import PodHavenKitTesting
import SwiftUI
import Testing
import UIKit

@testable import PodHaven

// Every text color keeps a 4.5:1 contrast on what the app puts text on, in light and dark mode, whether
// or not a UI test audits the screen.
@Suite("Text colors", .container)
@MainActor struct TextColorTests {
  @DynamicInjected(\.iTunesServiceSession) private var iTunesServiceSession

  nonisolated private static let texts: [(name: String, color: Color)] = [
    ("muted", .muted), ("danger", .danger), ("accent", .accentText),
  ]
  nonisolated private static let backgrounds: [(name: String, color: Color)] = [
    ("the screen", Color(uiColor: .systemBackground)),
    ("a grouped screen", Color(uiColor: .systemGroupedBackground)),
    ("a row", Color(uiColor: .secondarySystemGroupedBackground)),
  ]

  @Test(
    "text keeps its contrast",
    arguments: [UIUserInterfaceStyle.light, .dark],
    [UIUserInterfaceLevel.base, .elevated]
  )
  func textKeepsItsContrast(style: UIUserInterfaceStyle, level: UIUserInterfaceLevel) throws {
    let traits = traits(style, level)
    for background in Self.backgrounds {
      let behind = try RGB([background.color], traits)
      for text in Self.texts {
        let ratio = try RGB([text.color], traits, over: behind).contrast(with: behind)
        #expect(ratio >= 4.5, "\(text.name) on \(background.name) is \(ratio)")
      }
    }
  }

  @Test("an episode's date keeps its contrast on a new episode's tinted row")
  func mutedKeepsItsContrastOnANewEpisode() throws {
    for style in [UIUserInterfaceStyle.light, .dark] {
      let traits = traits(style, .base)
      let row = try RGB(
        [Color(uiColor: .secondarySystemGroupedBackground), .accentColor.opacity(0.25)],
        traits
      )
      #expect(try RGB([.muted], traits, over: row).contrast(with: row) >= 4.5)
    }
  }

  @Test(
    "white keeps its contrast on an unread badge and a prominent button",
    arguments: [Color.unreadBadge, .prominentButton]
  )
  func whiteKeepsItsContrast(on color: Color) throws {
    for style in [UIUserInterfaceStyle.light, .dark] {
      let traits = traits(style, .base)
      #expect(try RGB([.white], traits).contrast(with: RGB([color], traits)) >= 4.5)
    }
  }

  // The glass is as a screenshot showed it over the artwork that leaves it nearest to the icons: black in
  // light mode, and pure green in dark mode.
  @Test(
    "the expanded player's icons keep a 3:1 contrast on its glass",
    arguments: [
      (ColorScheme.light, UIUserInterfaceStyle.light, Color(red: 0.518, green: 0.518, blue: 0.518)),
      (.dark, .dark, Color(red: 0, green: 0.518, blue: 0)),
    ]
  )
  func playerIconsKeepTheirContrast(
    scheme: ColorScheme,
    style: UIUserInterfaceStyle,
    glass: Color
  ) throws {
    let on: [AppIcon] = [
      .loveEpisode, .likeEpisode, .dislikeEpisode, .notInterestedEpisode, .stopAfterEpisodeOn,
    ]
    let others: [AppIcon] = [
      .expandUp, .shareEpisode, .transcribeEpisode, .pauseTranscription, .resumeTranscription,
      .rateEpisode, .silence, .quietAudioProtection, .finishEpisode, .jumpToMaxPosition,
      .stopAfterEpisode, .previousChapter, .nextChapter, .seekBackward(15), .seekForward(30),
      .undoSeekBackward, .undoSeekForward, .playButton, .pauseButton,
    ]
    let traits = traits(style, .base)
    let behind = try RGB([glass], traits)
    for icon in on + others {
      let color = AppIconBackdrop.playerGlass.color(of: icon, for: scheme)
      let ratio = try RGB([color], traits, over: behind).contrast(with: behind)
      #expect(ratio >= 3, "\(icon) is \(ratio)")
      if scheme == .dark { #expect((color == .white) == others.contains(icon), "\(icon)") }
    }
  }

  // The UI tests' contrast check passes over these, and the system draws them in its own gray.
  @Test(
    "a menu picker's value keeps its contrast",
    arguments: [UIUserInterfaceStyle.light, .dark]
  )
  func menuPickersKeepTheirContrast(style: UIUserInterfaceStyle) async throws {
    try await checkMenuPickers(in: smartListEditor(), style)
    try await checkMenuPickers(in: NavigationStack { SettingsView() }, style)

    let podcast = DisplayedPodcast(try await Create.podcast())
    let settings = PodcastSettingsView(
      viewModel: PodcastDetailViewModel(podcast: podcast),
      settings: podcast.settings
    )
    try await checkMenuPickers(in: settings, style)
  }

  private func checkMenuPickers<Content: View>(
    in content: Content,
    _ style: UIUserInterfaceStyle
  ) async throws {
    let host = TestHostingController(rootView: content)
    host.overrideUserInterfaceStyle = style
    // Tall enough for the form to make every row.
    try await withHostedTestWindow(host, size: CGSize(width: 390, height: 2800)) { _ in
      let pickers = descendants(of: host.view)
        .compactMap { $0 as? UIButton }
        .filter { $0.showsMenuAsPrimaryAction && $0.configuration?.title != nil }
      try #require(!pickers.isEmpty)

      let traits = traits(style, .base)
      let row = try RGB([Color(uiColor: .secondarySystemGroupedBackground)], traits)
      for picker in pickers {
        let value = try #require(picker.configuration?.title)
        let color = Color(uiColor: try #require(picker.tintColor))
        let ratio = try RGB([color], traits, over: row).contrast(with: row)
        #expect(ratio >= 4.5, "\(value) is \(ratio)")
      }
    }
  }

  // The UI tests' contrast check passes over these too, and the system's gray is lighter still.
  @Test(
    "a text field's placeholder keeps its contrast",
    arguments: [UIUserInterfaceStyle.light, .dark]
  )
  func placeholdersKeepTheirContrast(style: UIUserInterfaceStyle) async throws {
    let feedback = FeedbackFormView()
    try await checkPlaceholders(["Name (optional)", "Email (optional)"], in: feedback, style)

    let tag = TagEditorView(viewModel: TagEditorViewModel())
    try await checkPlaceholders(["Name"], in: tag, style)

    let conditions: Set = ["Title", "Text", "Min", "Max", "Days"]
    try await checkPlaceholders(conditions, in: smartListEditor(), style)

    let feedURL = ManualFeedEntryView(viewModel: ManualFeedEntryViewModel())
    try await checkPlaceholders(["Paste entry here."], in: feedURL, style)

    let filter = SearchBar(text: .constant(""), prompt: "Filter episodes", searchIcon: .search)
    try await checkPlaceholders(["Filter episodes"], in: filter, style)

    let session = try #require(iTunesServiceSession as? FakeDataFetchable)
    await session.setDefaultHandler { _ in throw URLError(.notConnectedToInternet) }
    let search = SearchView(viewModel: SearchViewModel())
    try await checkPlaceholders(["Search podcasts"], in: search, style)

    let icons = NavigationStack { IconPickerView(selection: .constant(.tag)) }
    try await checkPlaceholders(["Search"], in: icons, style)
  }

  private func checkPlaceholders<Content: View>(
    _ placeholders: Set<String>,
    in content: Content,
    _ style: UIUserInterfaceStyle
  ) async throws {
    let host = TestHostingController(rootView: content)
    host.overrideUserInterfaceStyle = style
    // Tall enough for a form to make every row.
    try await withHostedTestWindow(host, size: CGSize(width: 390, height: 2800)) { _ in
      // UIKit shows a placeholder in a label inside its field.
      let labels = descendants(of: host.view)
        .filter { $0 is UITextField || $0 is UITextView }
        .flatMap(\.subviews)
        .compactMap { $0 as? UILabel }
      #expect(Set(labels.compactMap(\.text)) == placeholders)

      let traits = traits(style, .base)
      let row = try RGB([Color(uiColor: .secondarySystemGroupedBackground)], traits)
      for label in labels {
        let color = Color(uiColor: label.textColor)
        let ratio = try RGB([color], traits, over: row).contrast(with: row)
        #expect(ratio >= 4.5, "\(label.text ?? "") is \(ratio)")
      }
    }
  }

  // An editor whose conditions show every control.
  private func smartListEditor() -> SmartListEditorView {
    let viewModel = SmartListEditorViewModel()
    viewModel.topGroup.conditions = EditableCondition.Kind.allCases.map { kind in
      var condition = EditableCondition()
      condition.kind = kind
      condition.tagMembership = .hasTag
      return condition
    }
    return SmartListEditorView(viewModel: viewModel)
  }

  private func descendants(of view: UIView) -> [UIView] {
    [view] + view.subviews.flatMap(descendants)
  }

  @Test("the system's secondary label and blue fall short, so the measure can fail")
  func systemColorsFallShort() throws {
    let traits = traits(.light, .base)
    let white = try RGB([.white], traits)
    #expect(abs(try RGB([.black], traits).contrast(with: white) - 21) < 0.01)
    for color in [Color.secondary, .blue] {
      #expect(try RGB([color], traits, over: white).contrast(with: white) < 4.5)
    }
  }

  private func traits(
    _ style: UIUserInterfaceStyle,
    _ level: UIUserInterfaceLevel
  ) -> UITraitCollection {
    UITraitCollection {
      $0.userInterfaceStyle = style
      $0.userInterfaceLevel = level
    }
  }
}

// What a screen shows of colors laid over each other.
@MainActor private struct RGB {
  private let channels: [CGFloat]

  init(_ colors: [Color], _ traits: UITraitCollection, over back: RGB? = nil) throws {
    channels = try colors.reduce(back?.channels ?? [0, 0, 0]) { behind, color in
      let sRGB = try #require(CGColorSpace(name: CGColorSpace.sRGB))
      let resolved = UIColor(color).resolvedColor(with: traits).cgColor
      let converted = resolved.converted(to: sRGB, intent: .defaultIntent, options: nil)
      let components = try #require(converted?.components)
      return zip(components, behind).map { $0 * components[3] + $1 * (1 - components[3]) }
    }
  }

  // WCAG's contrast ratio.
  func contrast(with other: RGB) -> CGFloat {
    let (one, two) = (luminance, other.luminance)
    return (max(one, two) + 0.05) / (min(one, two) + 0.05)
  }

  private var luminance: CGFloat {
    let linear = channels.map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
    return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
  }
}
