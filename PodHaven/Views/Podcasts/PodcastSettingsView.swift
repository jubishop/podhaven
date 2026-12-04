// Copyright Justin Bishop, 2025

import FactoryKit
import SwiftUI

struct PodcastSettingsView: View {
  @DynamicInjected(\.userNotificationManager) private var notificationManager
  @DynamicInjected(\.transcriptionAvailability) private var transcriptionAvailability
  @DynamicInjected(\.userSettings) private var userSettings

  private let viewModel: PodcastDetailViewModel
  @State private var temp: PodcastSettings

  init(viewModel: PodcastDetailViewModel, settings: PodcastSettings) {
    self.viewModel = viewModel
    self._temp = State(initialValue: settings)
  }

  var body: some View {
    VStack {
      Text(viewModel.podcast.title)
        .font(.headline)
        .frame(maxWidth: .infinity)
        .padding()
        .background(.bar)

      Form {
        Section("Playback") {
          VStack(alignment: .leading, spacing: 24) {
            SettingsRow(infoText: SilenceSettingsHelp.text) {
              Text("Shorten Silence")
              Spacer()
            }

            Menu {
              Picker(
                "Shorten Silence",
                selection: Binding(
                  get: { temp.silenceMode },
                  set: {
                    temp.silenceMode = $0
                    viewModel.updateSettings(temp)
                  }
                )
              ) {
                Text(globalSilenceModeTitle).tag(SilenceMode?.none)
                ForEach(SilenceMode.allCases) { mode in
                  Text(mode.title).tag(Optional(mode))
                }
              }
            } label: {
              MenuPickerLabel(title: temp.silenceMode?.title ?? globalSilenceModeTitle)
            }
          }

          VStack(alignment: .leading, spacing: 24) {
            SettingsRow(infoText: QuietAudioProtectionHelp.text) {
              Text("Quiet Audio Protection")
              Spacer()
            }

            Menu {
              Picker(
                "Quiet Audio Protection",
                selection: Binding(
                  get: { temp.quietAudioProtection },
                  set: {
                    temp.quietAudioProtection = $0
                    viewModel.updateSettings(temp)
                  }
                )
              ) {
                Text(globalQuietAudioProtectionTitle).tag(QuietAudioProtection?.none)
                ForEach(QuietAudioProtection.allCases) { mode in
                  Text(mode.title).tag(Optional(mode))
                }
              }
            } label: {
              MenuPickerLabel(
                title: temp.quietAudioProtection?.title ?? globalQuietAudioProtectionTitle
              )
            }
          }

          VStack(alignment: .leading, spacing: 24) {
            SettingsRow(
              infoText: """
                Set a custom default playback speed for this podcast.  \
                When enabled, new episodes from this podcast will use this rate \
                instead of the global default.
                """
            ) {
              LabeledContent {
                Text(formattedPlaybackRate)
                  .foregroundStyle(.secondary)
              } label: {
                if temp.defaultPlaybackRate != nil {
                  Text("Playback Rate")
                } else {
                  Text("Playback Rate (Unset)")
                }
              }
            }

            HStack {
              Slider(
                value: Binding(
                  get: { temp.defaultPlaybackRate ?? userSettings.defaultPlaybackRate },
                  set: { temp.defaultPlaybackRate = $0 }
                ),
                in: 0.8...2.0,
                step: 0.1,
                onEditingChanged: { editing in
                  if !editing {
                    viewModel.updateSettings(temp)
                  }
                }
              )

              AppIcon.clear
                .imageButton {
                  temp.defaultPlaybackRate = nil
                  viewModel.updateSettings(temp)
                }
                .disabled(temp.defaultPlaybackRate == nil)
            }
          }
        }

        Section("Queue") {
          VStack(alignment: .leading, spacing: 24) {
            SettingsRow(
              infoText: """
                Automatically add new episodes from this podcast to your queue.  \
                Choose 'Never' to only manually add episodes, \
                'On Bottom' to add them at the end of your queue, \
                or 'On Top' to add them at the beginning.
                """
            ) {
              Text("Queue All Episodes")
              Spacer()
            }

            Picker("", selection: $temp.queueAllEpisodes) {
              Text("Never").tag(QueueAllEpisodes.never)
              Text("On Bottom").tag(QueueAllEpisodes.onBottom)
              Text("On Top").tag(QueueAllEpisodes.onTop)
            }
            .pickerStyle(.segmented)
            .onChange(of: temp.queueAllEpisodes) {
              viewModel.updateSettings(temp)
            }

            if temp.queueAllEpisodes != .never {
              SettingsRow(
                infoText: """
                  Limit how many of this podcast's episodes stay in your queue.  \
                  When a new episode is auto-queued, the oldest episodes beyond this \
                  limit are removed so only the latest ones remain.
                  """
              ) {
                Toggle("Limit Episodes", isOn: autoQueueLimitEnabled)
                Spacer(minLength: 0)
              }

              if let limit = temp.autoQueueLimit {
                LabeledContent {
                  Slider(
                    value: autoQueueLimitValue,
                    in: autoQueueLimitBounds,
                    step: 1,
                    onEditingChanged: { editing in
                      if !editing {
                        viewModel.updateSettings(temp)
                      }
                    }
                  )
                  .frame(maxWidth: 160)
                } label: {
                  Text(limit == 1 ? "Keep latest episode" : "Keep latest \(limit) episodes")
                }
                .labeledContentStyle(.stackedAtAccessibilitySizes)
              }
            }
          }

          subscriptionNote
        }

        Section("Storage") {
          VStack(alignment: .leading, spacing: 24) {
            SettingsRow(
              infoText: """
                Control how episodes from this podcast are cached.  \
                Choose 'Never' to only manually cache episodes, \
                'Cache' to automatically download and cache new episodes, \
                or 'Save' to also prevent cached episodes from being automatically deleted.
                """
            ) {
              Text("Cache All Episodes")
              Spacer()
            }

            Picker("", selection: $temp.cacheAllEpisodes) {
              Text("Never").tag(CacheAllEpisodes.never)
              Text("Cache").tag(CacheAllEpisodes.cache)
              Text("Save").tag(CacheAllEpisodes.save)
            }
            .pickerStyle(.segmented)
            .onChange(of: temp.cacheAllEpisodes) {
              viewModel.updateSettings(temp)
            }
          }

          subscriptionNote
        }

        if transcriptionAvailability.isAvailable {
          Section {
            SettingsRow(
              infoText: """
                Automatically add episodes discovered during a refresh to the \
                transcription queue. Existing episodes are unaffected.
                """
            ) {
              Toggle(
                "Transcribe New Episodes",
                isOn: $temp.alwaysTranscribeNewEpisodes
              )
              .toggleStyle(.stacked)
              .onChange(of: temp.alwaysTranscribeNewEpisodes) {
                viewModel.updateSettings(temp)
              }
            }

            subscriptionNote
          } header: {
            Text("Transcription")
          } footer: {
            Text("Warning: Enabling this for many podcasts can overflow the transcription queue.")
          }
        }

        Section("Recommendations") {
          VStack(alignment: .leading, spacing: 16) {
            SettingsRow(
              infoText: """
                How quickly older episodes from this podcast lose their freshness boost in \
                recommendations, expressed as the show's natural publish cadence.  Auto \
                detects the cadence from the feed's publish dates and tracks it as new \
                episodes arrive.  Pick a faster cadence (Hourly, Twice Daily, Daily) for \
                news-style shows, Twice Weekly or Weekly for most podcasts, Monthly for \
                less time-sensitive shows, and Evergreen for back-catalog or \
                narrative-archive content where episode age is immaterial.
                """,
              alignment: .center
            ) {
              LabeledContent("Freshness") {
                Picker("Freshness", selection: $temp.freshnessCadence) {
                  Text("Auto").tag(FreshnessCadence?.none)
                  ForEach(FreshnessCadence.allCases, id: \.self) { cadence in
                    Text(cadence.displayName).tag(FreshnessCadence?.some(cadence))
                  }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .onChange(of: temp.freshnessCadence) {
                  viewModel.updateSettings(temp)
                }
              }
            }

            if temp.freshnessCadence == nil {
              Text("Resolved to \(viewModel.inferredFreshnessCadence.displayName)")
                .font(.caption)
                .foregroundStyle(.secondary)
            }
          }
        }

        Section("Notifications") {
          SettingsRow(
            infoText: """
              Receive a notification when new episodes are available for this podcast.  \
              Notifications are triggered during background refresh.
              """
          ) {
            Toggle("Notify New Episodes", isOn: $temp.notifyNewEpisodes)
              .onChange(of: temp.notifyNewEpisodes) {
                viewModel.updateSettings(temp)
              }
            Spacer(minLength: 0)
          }

          if temp.notifyNewEpisodes && !notificationManager.isAuthorized {
            if notificationManager.isDenied {
              AppIcon.notificationsDisabled
                .labelButton {
                  AppInfo.openSettings()
                }
                .font(.footnote)
            } else if notificationManager.isNotDetermined {
              AppIcon.notificationsNotDetermined
                .labelButton {
                  Task { await notificationManager.requestAuthorizationIfNeeded() }
                }
                .font(.footnote)
            }
          }

          subscriptionNote
        }
      }
      .task {
        await notificationManager.refreshAuthorizationStatus()
      }
    }
  }

  // MARK: - Private Helpers

  @ViewBuilder
  private var subscriptionNote: some View {
    if !viewModel.podcast.subscribed {
      AppIcon.subscriptionRequired.label
        .font(.footnote)
        .foregroundStyle(.secondary)
    }
  }

  private var globalSilenceModeTitle: String {
    "Use Global (\(userSettings.silenceMode.title))"
  }

  private var globalQuietAudioProtectionTitle: String {
    "Use Global (\(userSettings.quietAudioProtection.title))"
  }

  private var formattedPlaybackRate: String {
    let rate = temp.defaultPlaybackRate ?? userSettings.defaultPlaybackRate
    return "\(rate.formatted(decimalPlaces: 1))×"
  }

  private var autoQueueLimitEnabled: Binding<Bool> {
    Binding(
      get: { temp.autoQueueLimit != nil },
      set: { isOn in
        temp.autoQueueLimit = isOn ? PodcastSettings.defaultAutoQueueLimit : nil
        viewModel.updateSettings(temp)
      }
    )
  }

  private var autoQueueLimitValue: Binding<Double> {
    Binding(
      get: { Double(temp.autoQueueLimit ?? PodcastSettings.defaultAutoQueueLimit) },
      set: { temp.autoQueueLimit = Int($0) }
    )
  }

  private var autoQueueLimitBounds: ClosedRange<Double> {
    let range = PodcastSettings.autoQueueLimitRange
    return Double(range.lowerBound)...Double(range.upperBound)
  }
}

// Matches a menu Picker's value, but wraps rather than truncating.
private struct MenuPickerLabel: View {
  let title: String

  var body: some View {
    Text("\(title) \(Text(AppIcon.menuPicker.rawImage).font(.footnote.weight(.semibold)))")
      .multilineTextAlignment(.leading)
      .foregroundStyle(Color.secondary)
  }
}

#if DEBUG
#Preview("Inherited Gentle Silence") {
  struct PreviewWrapper: View {
    @State private var settings: PodcastSettings?
    @State private var viewModel: PodcastDetailViewModel?

    var body: some View {
      Group {
        if let viewModel, let settings {
          PodcastSettingsView(viewModel: viewModel, settings: settings)
        } else {
          ProgressView()
        }
      }
      .task {
        Container.shared.userSettings().$silenceMode.new(.gentle)
        let podcast = try! await Create.podcast(title: "Sample Podcast")
        let displayed = DisplayedPodcast(podcast)
        settings = displayed.settings
        viewModel = PodcastDetailViewModel(podcast: displayed)
        viewModel?.appear()
      }
    }
  }

  return PreviewWrapper().preview()
}

#Preview("With Custom Default Rate") {
  struct PreviewWrapper: View {
    @State private var settings: PodcastSettings?
    @State private var viewModel: PodcastDetailViewModel?

    init() {
      Container.shared.userSettings().$defaultPlaybackRate.new(1.5)
    }

    var body: some View {
      Group {
        if let viewModel, let settings {
          PodcastSettingsView(viewModel: viewModel, settings: settings)
        } else {
          ProgressView()
        }
      }
      .task {
        let podcast = try! await Create.podcast(title: "Sample Podcast")
        let displayed = DisplayedPodcast(podcast)
        settings = displayed.settings
        viewModel = PodcastDetailViewModel(podcast: displayed)
        viewModel?.appear()
      }
    }
  }

  return PreviewWrapper().preview()
}

#Preview("Explicit Off and Custom Rate") {
  struct PreviewWrapper: View {
    @State private var settings: PodcastSettings?
    @State private var viewModel: PodcastDetailViewModel?

    var body: some View {
      Group {
        if let viewModel, let settings {
          PodcastSettingsView(viewModel: viewModel, settings: settings)
        } else {
          ProgressView()
        }
      }
      .task {
        let podcast = try! await Create.podcast(
          title: "Sample Podcast",
          defaultPlaybackRate: 1.5,
          silenceMode: .off,
          quietAudioProtection: .medium
        )
        let displayed = DisplayedPodcast(podcast)
        settings = displayed.settings
        viewModel = PodcastDetailViewModel(podcast: displayed)
        viewModel?.appear()
      }
    }
  }

  return PreviewWrapper().preview()
}

#Preview("Daily Freshness Cadence") {
  struct PreviewWrapper: View {
    @State private var settings: PodcastSettings?
    @State private var viewModel: PodcastDetailViewModel?

    var body: some View {
      Group {
        if let viewModel, let settings {
          PodcastSettingsView(viewModel: viewModel, settings: settings)
        } else {
          ProgressView()
        }
      }
      .task {
        let podcast = try! await Create.podcast(
          title: "Daily News",
          freshnessCadence: .daily
        )
        let displayed = DisplayedPodcast(podcast)
        settings = displayed.settings
        viewModel = PodcastDetailViewModel(podcast: displayed)
        viewModel?.appear()
      }
    }
  }

  return PreviewWrapper().preview()
}

#Preview("Evergreen Freshness Cadence - Large Text") {
  struct PreviewWrapper: View {
    @State private var settings: PodcastSettings?
    @State private var viewModel: PodcastDetailViewModel?

    var body: some View {
      Group {
        if let viewModel, let settings {
          PodcastSettingsView(viewModel: viewModel, settings: settings)
        } else {
          ProgressView()
        }
      }
      .task {
        let podcast = try! await Create.podcast(
          title: "Hardcore History",
          freshnessCadence: .evergreen
        )
        let displayed = DisplayedPodcast(podcast)
        settings = displayed.settings
        viewModel = PodcastDetailViewModel(podcast: displayed)
        viewModel?.appear()
      }
    }
  }

  return PreviewWrapper()
    .frame(width: 320)
    .environment(\.dynamicTypeSize, .xxxLarge)
    .preview()
}

#Preview("Auto Freshness Cadence") {
  struct PreviewWrapper: View {
    @State private var settings: PodcastSettings?
    @State private var viewModel: PodcastDetailViewModel?

    var body: some View {
      Group {
        if let viewModel, let settings {
          PodcastSettingsView(viewModel: viewModel, settings: settings)
        } else {
          ProgressView()
        }
      }
      .task {
        let podcast = try! await Create.podcast(title: "Auto Cadence Sample")
        let displayed = DisplayedPodcast(podcast)
        settings = displayed.settings
        viewModel = PodcastDetailViewModel(podcast: displayed)
        viewModel?.appear()
      }
    }
  }

  return PreviewWrapper().preview()
}

#Preview("Always Transcribe New Episodes") {
  struct PreviewWrapper: View {
    @State private var settings: PodcastSettings?
    @State private var viewModel: PodcastDetailViewModel?

    init() {
      Container.shared.transcriptionAvailability().$state.new(.available)
    }

    var body: some View {
      Group {
        if let viewModel, let settings {
          PodcastSettingsView(viewModel: viewModel, settings: settings)
        } else {
          ProgressView()
        }
      }
      .task {
        let podcast = try! await Create.podcast(
          title: "Daily News",
          alwaysTranscribeNewEpisodes: true
        )
        let displayed = DisplayedPodcast(podcast)
        settings = displayed.settings
        viewModel = PodcastDetailViewModel(podcast: displayed)
        viewModel?.appear()
      }
    }
  }

  return PreviewWrapper().preview()
}

private struct AutomationPreviewWrapper: View {
  @State private var settings: PodcastSettings?
  @State private var viewModel: PodcastDetailViewModel?

  let subscriptionDate: Date?

  init(subscriptionDate: Date?) {
    self.subscriptionDate = subscriptionDate
    Container.shared.transcriptionAvailability().$state.new(.available)
  }

  var body: some View {
    Group {
      if let viewModel, let settings {
        PodcastSettingsView(viewModel: viewModel, settings: settings)
      } else {
        ProgressView()
      }
    }
    .task {
      let podcast = try! await Create.podcast(
        title: "Automation Sample",
        subscriptionDate: subscriptionDate,
        queueAllEpisodes: .onBottom,
        autoQueueLimit: PodcastSettings.defaultAutoQueueLimit,
        cacheAllEpisodes: .cache,
        alwaysTranscribeNewEpisodes: true,
        notifyNewEpisodes: true
      )
      let displayed = DisplayedPodcast(podcast)
      settings = displayed.settings
      viewModel = PodcastDetailViewModel(podcast: displayed)
      viewModel?.appear()
    }
  }
}

#Preview("Subscribed Automation") {
  AutomationPreviewWrapper(subscriptionDate: Date()).preview()
}

#Preview("Unsubscribed Automation") {
  AutomationPreviewWrapper(subscriptionDate: nil).preview()
}

#Preview("Unsubscribed Automation - Large Text") {
  AutomationPreviewWrapper(subscriptionDate: nil)
    .frame(width: 320)
    .environment(\.dynamicTypeSize, .xxxLarge)
    .preview()
}

#Preview("Subscribed Automation - Accessibility Text") {
  AutomationPreviewWrapper(subscriptionDate: Date())
    .environment(\.dynamicTypeSize, .accessibility3)
    .preview()
}
#endif
