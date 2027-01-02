// Copyright Justin Bishop, 2025

import NukeUI
import PodHavenData
import PodHavenKit
import SwiftUI

struct ManualFeedEntryView: View {
  private static let urlField = "Feed URL"

  @Environment(\.dismiss) private var dismiss
  @FocusState private var isTextFieldFocused: Bool
  @State var viewModel: ManualFeedEntryViewModel

  var body: some View {
    ScrollViewReader { scroll in
      ScrollView {
        VStack(alignment: .leading, spacing: 24) {
          // Instructions
          VStack(alignment: .leading, spacing: 8) {
            Text("Add Feed URL")
              .font(.headline)
            Text("Paste the RSS feed URL of a podcast to subscribe to it directly.")
              .font(.subheadline)
              .foregroundStyle(.muted)
          }
          .padding(.top)

          // URL Input Field
          VStack(alignment: .leading, spacing: 8) {
            Text("Feed URL")
              .font(.subheadline)
              .fontWeight(.medium)

            TextField(placeholder: "Paste entry here.", text: $viewModel.urlText, axis: .vertical)
              .textFieldStyle(.roundedBorder)
              .lineLimit(3...6)
              .keyboardType(.URL)
              .autocorrectionDisabled()
              .textInputAutocapitalization(.never)
              .focused($isTextFieldFocused)
              .id(Self.urlField)
              // Larger type can grow the field behind the keyboard while the user types.
              .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.height
              } action: { _ in
                if isTextFieldFocused { scroll.scrollTo(Self.urlField) }
              }
          }

          // Submit Button & Error
          VStack(alignment: .leading, spacing: 16) {
            Button(
              action: {
                isTextFieldFocused = false
                Task {
                  if await viewModel.submitURL() {
                    dismiss()
                  }
                }
              },
              label: {
                HStack {
                  if case .loading = viewModel.state {
                    ProgressView()
                      .scaleEffect(0.8)
                      .tint(.muted)
                  } else {
                    AppIcon.subscribe.label
                  }
                }
                .frame(maxWidth: .infinity)
              }
            )
            .buttonStyle(.borderedProminent)
            .tint(.prominentButton)
            .disabled(!viewModel.canSubmit)

            // Error Display
            if case .error(let message) = viewModel.state {
              AppIcon.error.label(message)
                .font(.subheadline)
            }
          }

          // Preview Section
          switch viewModel.previewState {
          case .idle:
            EmptyView()

          case .loading:
            HStack {
              ProgressView()
              Text("Loading preview...")
                .font(.subheadline)
                .foregroundStyle(.muted)
            }
            .padding(.vertical, 8)

          case .loaded(let preview):
            VStack(alignment: .leading, spacing: 12) {
              HStack(spacing: 12) {
                PipelinedLazyImage(url: preview.image) { state in
                  if let image = state.image {
                    image
                      .resizable()
                      .aspectRatio(contentMode: .fill)
                  } else {
                    Color.gray.opacity(0.2)
                  }
                }
                .frame(width: 60, height: 60)
                .clipShape(RoundedRectangle(cornerRadius: 8))

                VStack(alignment: .leading, spacing: 4) {
                  Text(preview.title)
                    .font(.headline)
                    .lineLimit(2)

                  if let mostRecentDate = preview.mostRecentPostDate {
                    Text("Latest: \(mostRecentDate.formatted(date: .abbreviated, time: .omitted))")
                      .font(.caption)
                      .foregroundStyle(.muted)
                  }

                  Text("\(preview.episodeCount) episode\(preview.episodeCount == 1 ? "" : "s")")
                    .font(.caption)
                    .foregroundStyle(.muted)
                }

                Spacer()
              }
              .padding()
              .background(Color.gray.opacity(0.1))
              .clipShape(RoundedRectangle(cornerRadius: 12))
            }

          case .error(let message):
            AppIcon.error.label(message)
              .font(.subheadline)
          }
        }
        .padding()
      }
    }
  }
}
