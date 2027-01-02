// Copyright Justin Bishop, 2026

import FactoryKit
import PodHavenData
import PodHavenKit
import SwiftUI

struct TagEditorView: View {
  @DynamicInjected(\.sheet) private var sheet

  @State private var viewModel: TagEditorViewModel

  @FocusState private var nameFocused: Bool

  init(viewModel: TagEditorViewModel) {
    self.viewModel = viewModel
  }

  var body: some View {
    IconPickerStack(icon: $viewModel.icon) {
      Form {
        Section {
          TextField(placeholder: "Name", text: $viewModel.name)
            .textInputAutocapitalization(.words)
            .submitLabel(.done)
            .focused($nameFocused)
            .onSubmit { viewModel.save() }

          IconPickerLink(icon: viewModel.icon)
        }

        if case .edit = viewModel.mode {
          Section {
            Button(role: .destructive) {
              viewModel.deleteTag()
            } label: {
              Text("Delete Tag")
                .frame(maxWidth: .infinity, alignment: .center)
                .foregroundStyle(.danger)
            }
          }
        }
      }
      .navigationTitle(viewModel.mode == .create ? "New Tag" : "Edit Tag")
      .navigationBarTitleDisplayMode(.inline)
      .onFirstAppear {
        if viewModel.mode == .create {
          nameFocused = true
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
