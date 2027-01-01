// Copyright Justin Bishop, 2026

import FactoryKit
import PodHavenData
import PodHavenKit
import SwiftUI
import Tagged

struct SmartListEditorView: View {
  @DynamicInjected(\.sheet) private var sheet

  @State private var viewModel: SmartListEditorViewModel

  @FocusState private var titleFocused: Bool

  init(viewModel: SmartListEditorViewModel) {
    self.viewModel = viewModel
  }

  var body: some View {
    IconPickerStack(icon: $viewModel.icon) {
      Form {
        Section {
          TextField(placeholder: "Title", text: $viewModel.title)
            .focused($titleFocused)

          IconPickerLink(icon: viewModel.icon)
        }

        Section {
          Toggle("Show Unread Badge", isOn: $viewModel.showUnreadBadge)
        } footer: {
          Text(
            """
            Shows the number of newly added matching episodes since you last viewed this list.
            """
          )
          .foregroundStyle(.muted)
        }

        Section {
          Toggle("Always Show Podcast Art", isOn: $viewModel.alwaysShowPodcastImage)
        } footer: {
          Text(
            """
            When enabled, episodes in this list will always display the podcast \
            artwork instead of the episode-specific artwork.
            """
          )
          .foregroundStyle(.muted)
        }

        TitledSection("Conditions") {
          Picker("Match", selection: $viewModel.topGroup.combinator) {
            Text("All").tag(SmartListFilter.Combinator.all)
            Text("Any").tag(SmartListFilter.Combinator.any)
          }
          .pickerStyle(.segmented)

          ForEach(viewModel.topGroup.conditions) { condition in
            SmartListConditionRow(condition: $viewModel.topGroup.conditions[matching: condition]) {
              viewModel.removeTopCondition(condition.id)
            }
          }

          // The top group's add button precedes the groups so it sits beside
          // the rows it appends to; the group views carry their own.
          Button("Add Condition") { viewModel.addTopCondition() }
            .foregroundStyle(.accentText)

          ForEach(viewModel.groups) { group in
            SmartListGroupView(group: $viewModel.groups[matching: group]) {
              viewModel.removeGroup(group.id)
            }
          }

          Button("Add Group") { viewModel.addGroup() }
            .foregroundStyle(.accentText)
        }

        if let message = viewModel.validationMessage {
          Section {
            Text(message)
              .foregroundStyle(.danger)
          }
        } else if viewModel.matchesAllEpisodes {
          Section {
            Text("This list will match every episode.")
              .foregroundStyle(.muted)
          }
        }

        if case .edit = viewModel.mode {
          Section {
            Button("Delete Smart List", role: .destructive) { viewModel.requestDelete() }
              .foregroundStyle(.danger)
          }
        }
      }
      .navigationTitle(viewModel.mode == .create ? "New Smart List" : "Edit Smart List")
      .navigationBarTitleDisplayMode(.inline)
      .onFirstAppear {
        // Creating starts at the title; editing usually targets conditions.
        if viewModel.mode == .create {
          titleFocused = true
        }
      }
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          AppIcon.cancel.labelButton { sheet.dismiss() }
        }
        ToolbarItem(placement: .confirmationAction) {
          AppIcon.save.labelButton { viewModel.save() }
            .disabled(!viewModel.canSave)
        }
      }
    }
  }
}
