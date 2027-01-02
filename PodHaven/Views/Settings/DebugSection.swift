// Copyright Justin Bishop, 2025

import FactoryKit
import Logging
import PodHavenData
import PodHavenKit
import SwiftUI

struct DebugSection: View {
  @State private var viewModel = DebugSectionViewModel()

  private var pendingEmbeddingsLabel: String {
    if let pendingEmbeddings = viewModel.pendingEmbeddings {
      return "Embeddings remaining: \(pendingEmbeddings.formatted())"
    }
    return "Embeddings remaining: …"
  }

  private var dbStatsLabel: String {
    guard let dbStats = viewModel.dbStats else { return "Database: …" }
    let size = ByteCountFormatter.string(
      fromByteCount: Int64(dbStats.byteCount),
      countStyle: .file
    )
    let free = ByteCountFormatter.string(
      fromByteCount: Int64(dbStats.freeByteCount),
      countStyle: .file
    )
    let percent = Int((dbStats.freeFraction * 100).rounded())
    return "Database: \(size) (\(percent)% free · \(free))"
  }

  var body: some View {
    TitledSection("Debugging") {
      Text("Environment: \(AppInfo.environment.rawValue)")

      Text(pendingEmbeddingsLabel)
        .task(viewModel.loadPendingEmbeddings)

      Text(dbStatsLabel)
        .task(viewModel.loadDBStats)

      Button("Copy Device ID") {
        UIPasteboard.general.string = AppInfo.deviceIdentifier ?? "Unknown"
      }
      .foregroundStyle(.accentText)

      SettingsRow(
        infoText: """
          Installs a database write probe that logs commit rate, affected \
          tables, and sampled backtraces for every committed transaction — \
          used to trace runaway DB-write loops.
          """
      ) {
        Toggle("DB Write Probe", isOn: viewModel.enableWriteProbe)
      }

      #if DEBUG
      Text("in DEBUG")
      #else
      Text("Version \(AppInfo.version) (\(AppInfo.buildNumber))")
      Text("Built \(Date.usShortDateFormatWithTime.string(from: AppInfo.buildDate))")
      #endif

      Text("Git: \(AppInfo.gitCommitHash)")

      Button("Show Pending Background Tasks", action: viewModel.showPendingBackgroundTasks)
        .foregroundStyle(.accentText)

      LogFileExportButton(
        sourceURL: AppInfo.logFileURL,
        previewTitle: "PodHaven Logs",
        exportFilename: "log.ndjson",
        flushBeforeExport: true,
        label: { AppIcon.shareLogs.label.foregroundStyle(.accentText) }
      )

      LogFileExportButton(
        sourceURL: WidgetInfo.logFileURL,
        previewTitle: "Widget Logs",
        exportFilename: "widget-log.ndjson",
        flushBeforeExport: false,
        label: {
          AppIcon.shareLogs.label("Share Widget Logs")
            .foregroundStyle(.accentText)
        }
      )

      DatabaseExportButton()
    }
  }
}

private struct LogFileExportButton<Label: View>: View {
  let previewTitle: String
  let label: () -> Label

  @State private var viewModel: LogFileExportViewModel

  init(
    sourceURL: URL,
    previewTitle: String,
    exportFilename: String,
    flushBeforeExport: Bool,
    @ViewBuilder label: @escaping () -> Label
  ) {
    self._viewModel = State(
      initialValue: LogFileExportViewModel(
        sourceURL: sourceURL,
        exportFilename: exportFilename,
        flushBeforeExport: flushBeforeExport
      )
    )
    self.previewTitle = previewTitle
    self.label = label
  }

  var body: some View {
    switch AppInfo.environment {
    case .macDev:
      Button(action: viewModel.startExport, label: label)
        .fileExporter(
          isPresented: $viewModel.isExporting,
          document: viewModel.exportDocument,
          contentType: LogFilePayload.contentType,
          defaultFilename: viewModel.exportFilename,
          onCompletion: viewModel.completeExport
        )
    case .simulator:
      Button(action: viewModel.copyToHostDesktop, label: label)
    default:
      ShareLink(
        item: LogFileShareItem(
          sourceURL: viewModel.sourceURL,
          exportFilename: viewModel.exportFilename,
          flushBeforeExport: viewModel.flushBeforeExport
        ),
        preview: SharePreview(previewTitle),
        label: label
      )
    }
  }
}

private struct LogFileShareItem: Transferable {
  let sourceURL: URL
  let exportFilename: String
  let flushBeforeExport: Bool

  private static let log = Log.as(LogSubsystem.SettingsView.main)

  static var transferRepresentation: some TransferRepresentation {
    DataRepresentation(exportedContentType: LogFilePayload.contentType) { item in
      do {
        let payload = try LogFilePayload.load(
          sourceURL: item.sourceURL,
          exportFilename: item.exportFilename,
          flushBeforeExport: item.flushBeforeExport
        )
        return payload.data
      } catch {
        log.caughtError("Log export: failed to prepare \(item.exportFilename)", error)
        throw error
      }
    }
    .suggestedFileName { item in item.exportFilename }
  }
}

private struct DatabaseExportButton: View {
  @InjectedObservable(\.databaseExportViewModel) private var viewModel

  var body: some View {
    Button(
      action: { Task { await export() } },
      label: {
        HStack {
          AppIcon.shareDatabase.label
            .foregroundStyle(.accentText)
          if viewModel.state == .preparing {
            Spacer()
            ProgressView()
          }
        }
      }
    )
    .disabled(viewModel.state != .idle)
  }

  private func export() async {
    switch AppInfo.environment {
    case .macDev: await viewModel.startExport()
    case .simulator: await viewModel.copyToHostDesktop()
    default: await viewModel.startSharing()
    }
  }
}

// Belongs on the whole form: a row presents nothing while it is scrolled off screen.
struct DatabaseExportPresenter: ViewModifier {
  @InjectedObservable(\.databaseExportViewModel) private var viewModel

  func body(content: Content) -> some View {
    content
      .keyboardSafe($viewModel.isExporting) { form, isPresented in
        form.fileMover(
          isPresented: isPresented,
          file: viewModel.exportedFile,
          onCompletion: { result in Task { await viewModel.completeExport(result) } },
          onCancellation: { Task { await viewModel.removeSnapshot() } }
        )
      }
      .keyboardSafe($viewModel.sharedSnapshot) { form, snapshot in
        form.sheet(
          item: snapshot,
          onDismiss: { Task { await viewModel.removeSnapshot() } },
          content: { snapshot in
            ShareSheet(url: snapshot.url)
              .presentationDetents([.medium, .large])
          }
        )
      }
  }
}
