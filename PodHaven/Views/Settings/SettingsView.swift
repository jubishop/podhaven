// Copyright Justin Bishop, 2025

import FactoryKit
import PodHavenData
import PodHavenKit
import SwiftUI

struct SettingsView: View {
  @DynamicInjected(\.navigation) private var navigation
  @DynamicInjected(\.transcriptionAvailability) private var transcriptionAvailability
  @DynamicInjected(\.userSettings) private var userSettings

  private static let githubURL = URL(string: "https://github.com/jubishop/podhaven")
  private static let discordURL = URL(string: "https://discord.gg/cMCJeuVY2f")
  private static let websiteURL = URL(string: "https://artisanalsoftware.com/podhaven")
  private static let privacyPolicyURL = URL(
    string: "https://artisanalsoftware.com/podhaven/privacy"
  )

  @State private var viewModel = SettingsViewModel()
  @State private var tempMaxQueueLength: Double
  @State private var tempMaxRecommendedEpisodes: Double
  @State private var tempMaxTranscriptionQueueLength: Double

  init() {
    let userSettings = Container.shared.userSettings()
    self._tempMaxQueueLength = State(
      initialValue: Double(userSettings.maxQueueLength)
    )
    self._tempMaxRecommendedEpisodes = State(
      initialValue: Double(userSettings.maxRecommendedEpisodesInUpNext)
    )
    self._tempMaxTranscriptionQueueLength = State(
      initialValue: Double(userSettings.boundedMaxTranscriptionQueueLength)
    )
  }

  private var formattedCacheSize: String {
    let sizeGB = userSettings.cacheSizeLimitGB
    guard sizeGB < 1.0 else {
      return "\(sizeGB.formatted(decimalPlaces: 1)) GB"
    }
    let sizeMB = Int(sizeGB * 1000)
    return "\(sizeMB) MB"
  }

  private var formattedPlaybackRate: String {
    "\(userSettings.defaultPlaybackRate.formatted(decimalPlaces: 1))×"
  }

  private var formattedMaxQueueLength: String {
    "\(Int(tempMaxQueueLength)) ep"
  }

  private var formattedMaxRecommendedEpisodes: String {
    let count = Int(tempMaxRecommendedEpisodes)
    return count == 0 ? "Off" : "\(count) ep"
  }

  private var formattedMaxTranscriptionQueueLength: String {
    "\(Int(tempMaxTranscriptionQueueLength)) ep"
  }

  private var formattedPodcastAffinityWeight: String {
    let percent = Int((userSettings.podcastAffinityWeight * 100).rounded())
    return percent == 0 ? "Off" : "\(percent)%"
  }

  var body: some View {
    NavStack(manager: navigation.settings) {
      Form {
        TitledSection("Importing / Exporting") {
          NavigationLink(
            value: Navigation.Destination.settingsSection(.opml),
            label: { Text("OPML") }
          )
        }

        TitledSection("Organization") {
          NavigationLink(
            value: Navigation.Destination.settingsSection(.tags),
            label: { Text("Tags") }
          )
        }

        if transcriptionAvailability.isAvailable {
          TitledSection("Transcription") {
            NavigationLink(
              value: Navigation.Destination.settingsSection(.transcriptionQueue),
              label: { Text("Transcription Queue") }
            )

            VStack(alignment: .leading, spacing: 24) {
              SettingsRow(
                infoText: """
                  Maximum number of episodes in the transcription queue, including \
                  active work. Lowering the limit preserves existing work; new episodes \
                  can be added after the queue drains below the selected limit.
                  """
              ) {
                LabeledContent("Max Queue Length") {
                  Text(formattedMaxTranscriptionQueueLength)
                    .foregroundStyle(.muted)
                }
              }

              Slider(
                value: $tempMaxTranscriptionQueueLength,
                in: Double(
                  UserSettings.transcriptionQueueLengthRange.lowerBound
                )...Double(UserSettings.transcriptionQueueLengthRange.upperBound),
                step: 10,
                onEditingChanged: { editing in
                  if !editing {
                    userSettings.$maxTranscriptionQueueLength.new(
                      Int(tempMaxTranscriptionQueueLength)
                    )
                  }
                }
              )
            }
          }
        }

        TitledSection("Gestures") {
          NavigationLink(
            value: Navigation.Destination.settingsSection(.swipeActions),
            label: { Text("Swipe Left Actions") }
          )
        }

        TitledSection("Playback") {
          VStack(alignment: .leading, spacing: 24) {
            SettingsRow(infoText: SilenceSettingsHelp.text) {
              Text("Shorten Silence")
              Spacer()
            }

            Picker("Shorten Silence", selection: userSettings.$silenceMode.binding) {
              ForEach(SilenceMode.allCases) { mode in
                Text(mode.title).tag(mode)
              }
            }
            .labelsHidden()
            .tint(.muted)
          }

          VStack(alignment: .leading, spacing: 24) {
            SettingsRow(infoText: QuietAudioProtectionHelp.text) {
              Text("Quiet Audio Protection")
              Spacer()
            }

            Picker("Quiet Audio Protection", selection: userSettings.$quietAudioProtection.binding)
            {
              ForEach(QuietAudioProtection.allCases) { mode in
                Text(mode.title).tag(mode)
              }
            }
            .labelsHidden()
            .tint(.muted)
          }

          VStack(alignment: .leading, spacing: 24) {
            SettingsRow(
              infoText: """
                The default playback speed for new episodes. \
                This rate will be applied when you start playing an episode for the first time.
                """
            ) {
              LabeledContent("Default Playback Rate") {
                Text(formattedPlaybackRate)
                  .foregroundStyle(.muted)
              }
            }

            Slider(
              value: userSettings.$defaultPlaybackRate.binding,
              in: 0.8...2.0,
              step: 0.1
            )
          }

          VStack(alignment: .leading, spacing: 24) {
            SettingsRow(
              infoText: """
                Controls what happens when you use the Next Track button \
                on physical inputs like car controls, the lock screen, or control center. \
                Choose "Next Episode" to skip to the next episode in your queue, \
                "Skip Interval" to jump forward/backward using your custom skip interval, \
                or "Next Chapter" to navigate between chapters when available \
                (falls back to Skip Interval when no chapters are found).
                """
            ) {
              Text("Next Track Behavior")
              Spacer()
            }

            Picker("Next Track Behavior", selection: userSettings.$nextTrackBehavior.binding) {
              ForEach(UserSettings.NextTrackBehavior.allCases) { behavior in
                Text(behavior.rawValue).tag(behavior)
              }
            }
            .labelsHidden()
            .tint(.muted)
          }

          VStack(alignment: .leading, spacing: 24) {
            SettingsRow(
              infoText: """
                The time interval (in seconds) to skip forward when using skip controls \
                on the lock screen, control center, or in-app player.
                """
            ) {
              Text("Skip Forward Interval")
              Spacer()
            }

            Picker("Skip Forward Interval", selection: userSettings.$skipForwardInterval.binding) {
              Text("5 sec").tag(5.0)
              Text("10 sec").tag(10.0)
              Text("15 sec").tag(15.0)
              Text("30 sec").tag(30.0)
              Text("45 sec").tag(45.0)
              Text("60 sec").tag(60.0)
              Text("75 sec").tag(75.0)
              Text("90 sec").tag(90.0)
            }
            .labelsHidden()
            .tint(.muted)
          }

          VStack(alignment: .leading, spacing: 24) {
            SettingsRow(
              infoText: """
                The time interval (in seconds) to skip backward when using skip controls \
                on the lock screen, control center, or in-app player.
                """
            ) {
              Text("Skip Backward Interval")
              Spacer()
            }

            Picker("Skip Backward Interval", selection: userSettings.$skipBackwardInterval.binding)
            {
              Text("5 sec").tag(5.0)
              Text("10 sec").tag(10.0)
              Text("15 sec").tag(15.0)
              Text("30 sec").tag(30.0)
              Text("45 sec").tag(45.0)
              Text("60 sec").tag(60.0)
              Text("75 sec").tag(75.0)
              Text("90 sec").tag(90.0)
            }
            .labelsHidden()
            .tint(.muted)
          }

          SettingsRow(
            infoText: """
              When enabled, sliding the progress bar will temporarily replace the skip backward \
              button with an undo button, allowing you to return to your previous position \
              if you accidentally seek.
              """
          ) {
            Toggle("Enable Undo Seek", isOn: userSettings.$enableUndoSeek.binding)
          }

          SettingsRow(
            infoText: """
              When enabled, you can drag the progress bar to seek from the lock screen, \
              Control Center, and CarPlay. Disable to keep from accidentally moving your \
              position; the skip buttons and the progress display stay available.
              """
          ) {
            Toggle(
              "Command Center Scrubbing",
              isOn: userSettings.$commandCenterScrubbingEnabled.binding
            )
            .toggleStyle(.stacked)
          }

          SettingsRow(
            infoText: """
              Choose what the Like button does on car controls, headphones, \
              and other remotes to the currently playing episode. \
              "Add Tag" assigns a tag you pick; it appears only once you have tags.
              """
          ) {
            LabeledContent("Like Button") {
              CommandCenterLikeMenu()
            }
          }

          SettingsRow(
            infoText: """
              Choose what the Dislike button does on car controls, headphones, \
              and other remotes to the currently playing episode. \
              "Add Tag" assigns a tag you pick; it appears only once you have tags.
              """
          ) {
            LabeledContent("Dislike Button") {
              CommandCenterDislikeMenu()
            }
          }
        }

        TitledSection("Appearance") {
          VStack(alignment: .leading, spacing: 24) {
            SettingsRow(
              infoText: """
                Choose how the app appearance adapts to your preferences.  \
                'System' follows your device's light or dark mode setting, \
                while 'Light' and 'Dark' force that mode regardless of system settings.
                """
            ) {
              Text("Appearance Mode")
              Spacer()
            }

            Picker("", selection: userSettings.$appearanceMode.binding) {
              Text("System").tag(UserSettings.AppearanceMode.system)
              Text("Light").tag(UserSettings.AppearanceMode.light)
              Text("Dark").tag(UserSettings.AppearanceMode.dark)
            }
            .pickerStyle(.segmented)
          }

          SettingsRow(
            infoText: """
              When enabled, \
              the Playbar will automatically shrink when you scroll down, \
              giving you more screen space to view content.  \
              Scroll back up to reveal them again.
              """
          ) {
            Toggle("Shrink Playbar", isOn: userSettings.$shrinkPlayBarOnScroll.binding)
          }

          SettingsRow(
            infoText: """
              When enabled, \
              episode lists will show the time remaining instead of the total duration \
              for episodes you've started listening to.
              """
          ) {
            Toggle(
              "Show Time Remaining",
              isOn: userSettings.$showTimeRemainingInEpisodeLists.binding
            )
          }
        }

        TitledSection("Recommendations") {
          VStack(alignment: .leading, spacing: 24) {
            SettingsRow(
              infoText: """
                Controls how much of what your episodes have in common is removed \
                before comparing them with what you've liked and listened to. \
                'Focused', the default, removes only what's average across your library. \
                'Exploratory' also removes the strongest patterns that remain, \
                which mostly reflect a podcast's format \
                (daily news vs. long-form narrative). \
                Which one recommends a wider range of podcasts depends on your library.
                """
            ) {
              Text("Recommendation Diversity")
              Spacer()
            }

            Picker("", selection: userSettings.$recommendationDeconeMode.binding) {
              Text("Focused").tag(UserSettings.RecommendationDeconeMode.focused)
              Text("Exploratory").tag(UserSettings.RecommendationDeconeMode.exploratory)
            }
            .pickerStyle(.segmented)
          }

          VStack(alignment: .leading, spacing: 24) {
            SettingsRow(
              infoText: """
                How much weight to give a candidate's podcast affinity \
                (how positively you've rated other episodes from the same podcast) \
                versus its content similarity to your listening history. \
                Lower values favor pure content similarity; \
                higher values favor podcasts you've already engaged with. \
                The similarity term always takes the remaining weight.
                """
            ) {
              LabeledContent("Podcast Affinity") {
                Text(formattedPodcastAffinityWeight)
                  .foregroundStyle(.muted)
              }
            }
            Slider(
              value: userSettings.$podcastAffinityWeight.binding,
              in: 0.0...0.5,
              step: 0.05
            )
          }
        }

        TitledSection("Up Next") {
          SettingsRow(
            infoText: """
              When enabled, \
              the currently playing episode will be shown at the top of the Up Next queue.
              """
          ) {
            Toggle("Show Now Playing", isOn: userSettings.$showNowPlayingInUpNext.binding)
          }

          SettingsRow(
            infoText: """
              When enabled, \
              episodes in the Up Next queue will always display the podcast artwork \
              instead of the episode-specific artwork.
              """
          ) {
            Toggle(isOn: userSettings.$alwaysShowPodcastImageInUpNext.binding) {
              VStack(alignment: .leading, spacing: 2) {
                Text("Always Show Podcast Art")
                Text("in Queue")
                  .foregroundStyle(.muted)
              }
            }
            .toggleStyle(.stacked)
          }

          SettingsRow(
            infoText: """
              When enabled, \
              recommended episodes in Up Next will always display the podcast artwork \
              instead of the episode-specific artwork.
              """
          ) {
            Toggle(
              isOn: userSettings.$alwaysShowPodcastImageForUpNextRecommendations.binding
            ) {
              VStack(alignment: .leading, spacing: 2) {
                Text("Always Show Podcast Art")
                Text("for Recommendations")
                  .foregroundStyle(.muted)
              }
            }
            .toggleStyle(.stacked)
          }

          SettingsRow(
            infoText: """
              When enabled, the currently playing episode will always display \
              the podcast artwork instead of the episode-specific artwork — \
              in the Playbar, the lock screen, the Now Playing widget, \
              and at the top of the Up Next queue.
              """
          ) {
            Toggle(isOn: userSettings.$alwaysShowPodcastImageForOnDeck.binding) {
              VStack(alignment: .leading, spacing: 2) {
                Text("Always Show Podcast Art")
                Text("for Now Playing")
                  .foregroundStyle(.muted)
              }
            }
            .toggleStyle(.stacked)
          }

          VStack(alignment: .leading, spacing: 24) {
            SettingsRow(
              infoText: """
                Maximum number of episodes that can be in your queue. \
                When adding episodes to the end, \
                as many as possible will be added up to the limit. \
                When adding episodes to the beginning, episodes will be removed from the end \
                if necessary to stay within the limit.
                """
            ) {
              LabeledContent("Max Queue Length") {
                Text(formattedMaxQueueLength)
                  .foregroundStyle(.muted)
              }
            }
            Slider(
              value: $tempMaxQueueLength,
              in: 10...100,
              step: 10,
              onEditingChanged: { editing in
                if !editing {
                  viewModel.commitMaxQueueLength(Int(tempMaxQueueLength))
                }
              }
            )
          }

          VStack(alignment: .leading, spacing: 24) {
            SettingsRow(
              infoText: """
                Number of recommended episodes shown below the queue in Up Next. \
                Set to Off to hide the recommendations section entirely. \
                Recommendations don't appear until you've rated or listened to at \
                least \(RecommendationEngine.minimumDataThreshold) episodes.
                """
            ) {
              LabeledContent("Recommended Episodes") {
                Text(formattedMaxRecommendedEpisodes)
                  .foregroundStyle(.muted)
              }
            }
            Slider(
              value: $tempMaxRecommendedEpisodes,
              in: 0...20,
              step: 1,
              onEditingChanged: { editing in
                if !editing {
                  userSettings.$maxRecommendedEpisodesInUpNext.new(
                    Int(tempMaxRecommendedEpisodes)
                  )
                }
              }
            )
          }

          SettingsRow(
            infoText: """
              When enabled, finishing an episode with an empty queue will automatically \
              play your top recommended episode. Turn off to stop playback at the end of \
              an episode when nothing else is queued.
              """
          ) {
            Toggle(
              "Auto-play Recommendation",
              isOn: userSettings.$autoPlayTopRecommendationWhenQueueEmpty.binding
            )
            .toggleStyle(.stacked)
          }
        }

        TitledSection("Storage") {
          VStack(alignment: .leading, spacing: 24) {
            SettingsRow(
              infoText: """
                Maximum size for downloaded episode storage. \
                When the cache reaches this limit, \
                the oldest downloaded episodes will be automatically removed \
                to make space for new downloads. \
                Episodes marked as Saved will never be deleted.
                """
            ) {
              LabeledContent("Cache Size Limit") {
                Text(formattedCacheSize)
                  .foregroundStyle(.muted)
              }
            }
            Slider(
              value: userSettings.$cacheSizeLimitGB.binding,
              in: 0.5...20.0,
              step: 0.5
            )
          }
        }

        TitledSection("Privacy") {
          SettingsRow(
            infoText: """
              When enabled, PodHaven automatically reports its crashes, hangs, slowdowns, \
              and errors to its developer, along with its recent logs, \
              which can name what you play. \
              It also sends a record of each Siri request, such as when you made it, \
              how long it took, whether it worked, and whether CarPlay was connected. \
              That record never says what you asked for. \
              Turning this off takes effect right away and deletes reports \
              that are still waiting to be sent. \
              Messages you write in Send Feedback are sent either way.
              """
          ) {
            Toggle("Send Problem Reports", isOn: $viewModel.sendsProblemReports)
          }

          if let url = Self.privacyPolicyURL {
            Link("Privacy Policy", destination: url)
              .foregroundStyle(.accentText)
          }
        }

        if AppInfo.environment.isRelease {
          TitledSection("Feedback") {
            NavigationLink(
              value: Navigation.Destination.settingsSection(.feedback),
              label: { Text("Send Feedback") }
            )
          }
        }

        if AppInfo.environment.allowsDiagnostics {
          DebugSection()
        }
      }
      .navigationTitle("Settings")
      .modifier(DatabaseExportPresenter())
      .toolbar {
        ToolbarItem(placement: .topBarTrailing) {
          Menu {
            if AppInfo.environment.isRelease {
              Button {
                navigation.showFeedback()
              } label: {
                AppIcon.sendFeedback.rawLabel
              }
              Divider()
            }
            if let url = Self.githubURL {
              Link(destination: url) {
                AppIcon.github.rawLabel
              }
            }
            if let url = Self.discordURL {
              Link(destination: url) {
                AppIcon.discord.rawLabel
              }
            }
            if let url = Self.websiteURL {
              Link(destination: url) {
                AppIcon.website.rawLabel("PodHaven Website")
              }
            }
          } label: {
            AppIcon.moreActions.image
          }
        }
      }
    }
  }
}
