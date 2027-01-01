// Copyright Justin Bishop, 2026

import FactoryKit
import PodHavenData
import PodHavenKit
import SwiftUI

// The navigation stack of a form that opens the icon picker from an `IconPickerLink`.
struct IconPickerStack<Root: View>: View {
  @DynamicInjected(\.uiApplication) private var uiApplication

  @Binding var icon: LucideIcon
  @ViewBuilder let root: () -> Root

  @State private var path: [IconPickerLink.Destination] = []

  var body: some View {
    NavigationStack(
      path: Binding(
        get: { path },
        set: { newPath in
          uiApplication.endEditing(before: newPath, replaces: path)
          path = newPath
        }
      )
    ) {
      root()
        .navigationDestination(for: IconPickerLink.Destination.self) { _ in
          IconPickerView(selection: $icon)
        }
    }
  }
}

struct IconPickerLink: View {
  enum Destination: Hashable {
    case iconPicker
  }

  let icon: LucideIcon

  @ScaledMetric(relativeTo: .body) private var iconSize: CGFloat = 24

  var body: some View {
    NavigationLink(value: Destination.iconPicker) {
      LabeledContent("Icon") {
        LucideIconView(icon: icon)
          .frame(width: iconSize, height: iconSize)
          .foregroundStyle(.primary)
      }
    }
  }
}

struct IconPickerView: View {
  @Binding var selection: LucideIcon

  @Environment(\.dismiss) private var dismiss

  @State private var search = ""

  @ScaledMetric(relativeTo: .body) private var iconSize: CGFloat = 30
  @ScaledMetric(relativeTo: .caption2) private var minimumColumnWidth: CGFloat = 64

  private var columns: [GridItem] {
    [GridItem(.adaptive(minimum: minimumColumnWidth), spacing: 12)]
  }

  var body: some View {
    ScrollView {
      LazyVGrid(columns: columns, spacing: 16, pinnedViews: [.sectionHeaders]) {
        ForEach(filteredGroups) { group in
          Section {
            ForEach(group.entries) { entry in
              iconButton(entry)
            }
          } header: {
            header(group.category)
          }
        }
      }
      .padding(.horizontal)
    }
    .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always))
    .mutedSearchPrompt()
    .autocorrectionDisabled()
    .textInputAutocapitalization(.never)
    .navigationTitle("Choose Icon")
    .navigationBarTitleDisplayMode(.inline)
    .overlay {
      if filteredGroups.isEmpty {
        ContentUnavailableView {
          // AppIcon's own label would read the search as Markdown.
          Label {
            Text(verbatim: "No Results for “\(search)”")
          } icon: {
            AppIcon.search.image
          }
        } description: {
          Text("Check the spelling or try a new search.")
            .foregroundStyle(.muted)
        }
      }
    }
  }

  private func iconButton(_ entry: LucideIcon.Entry) -> some View {
    let isSelected = entry.icon == selection
    return Button {
      selection = entry.icon
      dismiss()
    } label: {
      VStack(spacing: 4) {
        LucideIconView(icon: entry.icon)
          .frame(width: iconSize, height: iconSize)
          .foregroundStyle(isSelected ? Color.accentColor : .primary)
        Text(entry.label)
          .font(.caption2)
          .lineLimit(1)
          .minimumScaleFactor(0.7)
          .foregroundStyle(.muted)
      }
      .frame(maxWidth: .infinity)
      .padding(.vertical, 8)
      .background(
        RoundedRectangle(cornerRadius: 10)
          .fill(isSelected ? Color.accentColor.opacity(0.15) : Color.clear)
      )
    }
    .buttonStyle(.plain)
  }

  private func header(_ category: LucideIcon.Category) -> some View {
    Text(category.rawValue)
      .font(.subheadline.weight(.semibold))
      .padding(.leading, 8)
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.vertical, 6)
      .background(.bar)
  }

  private var filteredGroups: [LucideIcon.Group] {
    let query = search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard !query.isEmpty else { return LucideIcon.groups }
    return LucideIcon.groups.compactMap { group in
      let entries = group.entries.filter {
        $0.label.lowercased().contains(query) || $0.icon.rawValue.contains(query)
      }
      return entries.isEmpty ? nil : LucideIcon.Group(category: group.category, entries: entries)
    }
  }
}
