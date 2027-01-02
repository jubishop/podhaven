// Copyright Justin Bishop, 2026

import PhotosUI
import PodHavenData
import PodHavenKit
import SwiftUI

struct FeedbackFormView: View {
  @Environment(\.dismiss) private var dismiss
  @State private var viewModel = FeedbackFormViewModel()
  @State private var selectedPhotos: [PhotosPickerItem] = []
  @State private var isPickingPhotos = false

  var body: some View {
    let photos = viewModel.photoData.current
    let hasSelectedPhotos = !selectedPhotos.isEmpty
    let photoPreparationFailureCount = viewModel.photoPreparationFailureCount

    Form {
      Section {
        TextEditor(text: $viewModel.message)
          .frame(minHeight: 120)
      } footer: {
        Text("Your app logs will be attached automatically.")
          .foregroundStyle(.muted)
      }

      Section {
        FeedbackPhotosView(photos: photos)

        if viewModel.isPreparingPhotos {
          ProgressView("Preparing Photos")
            .foregroundStyle(.muted)
        }

        if photoPreparationFailureCount > 0 {
          AppIcon.error.label(
            photoPreparationFailureCount == 1
              ? """
              1 selected photo couldn't be attached. Use Remove All Photos, then reattach it to \
              try again.
              """
              : """
              \(photoPreparationFailureCount) selected photos couldn't be attached. \
              Use Remove All Photos, then reattach them to try again.
              """
          )
        }

        AppIcon.attachPhotos
          .labelButton(hasSelectedPhotos ? "Edit Photos" : "Attach Photos") {
            isPickingPhotos = true
          }
          .foregroundStyle(.accentText)

        if hasSelectedPhotos {
          Button("Remove All Photos", role: .destructive) {
            selectedPhotos = []
            viewModel.removePhotos()
          }
          .foregroundStyle(.danger)
        }
      } header: {
        Text("Photos")
          .foregroundStyle(.muted)
      } footer: {
        Text("You can attach up to \(FeedbackFormViewModel.maximumPhotoCount) photos.")
          .foregroundStyle(.muted)
      }

      Section {
        TextField(placeholder: "Name (optional)", text: $viewModel.name)
          .textContentType(.name)
        TextField(placeholder: "Email (optional)", text: $viewModel.email)
          .textContentType(.emailAddress)
          .keyboardType(.emailAddress)
          .textInputAutocapitalization(.never)
      }
    }
    .keyboardSafe($isPickingPhotos) { form, isPresented in
      form.photosPicker(
        isPresented: isPresented,
        selection: $selectedPhotos,
        maxSelectionCount: FeedbackFormViewModel.maximumPhotoCount,
        selectionBehavior: .ordered,
        matching: .images
      )
    }
    .onChange(of: selectedPhotos) { _, newItems in
      viewModel.selectedPhotosChanged(newItems)
    }
    .navigationTitle("Send Feedback")
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      ToolbarItem(placement: .confirmationAction) {
        AppIcon.send
          .labelButton {
            if viewModel.sendFeedback()?.dismissesForm == true {
              dismiss()
            }
          }
          .disabled(!viewModel.canSend)
      }
    }
  }
}
