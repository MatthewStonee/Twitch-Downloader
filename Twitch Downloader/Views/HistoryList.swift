import AppKit
import SwiftUI

/// Finished and failed downloads, newest first, filtered by the search field.
struct HistoryList: View {
    @Environment(AppEnvironment.self) private var environment
    @Binding var selection: Set<HistoryEntry.ID>
    var query: String

    private var history: HistoryStore { environment.history }

    var body: some View {
        let entries = HistoryEntry.filter(history.entries, query: query)
        Group {
            if history.entries.isEmpty {
                Text("No History").foregroundStyle(.secondary)
            } else if entries.isEmpty {
                ContentUnavailableView.search(text: query)
            } else {
                List(entries, selection: $selection) { entry in
                    HistoryRow(entry: entry,
                               downloadAgain: { downloadAgain(entry) },
                               remove: { remove([entry.id]) })
                        .tag(entry.id)
                }
                .listStyle(.inset)
                .frame(minHeight: 32)
                .onDeleteCommand { remove(HistoryEntry.visibleSelection(selection, in: history.entries, query: query)) }
                .accessibilityIdentifier("history.list")
            }
        }
        .frame(maxHeight: .infinity)
    }

    private func downloadAgain(_ entry: HistoryEntry) {
        environment.enqueue(entry.options, title: entry.title)
    }

    private func remove(_ ids: Set<HistoryEntry.ID>) {
        history.remove(ids: ids)
        selection.subtract(ids)
    }
}

struct HistoryRow: View {
    let entry: HistoryEntry
    var downloadAgain: () -> Void
    var remove: () -> Void

    /// Checked when the row renders; cheap (one stat) and catches files moved or deleted later.
    private var fileExists: Bool {
        FileManager.default.fileExists(atPath: entry.outputPath)
    }

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: entry.failureMessage == nil ? "checkmark.circle.fill" : "xmark.octagon.fill")
                .foregroundStyle(entry.failureMessage == nil ? .green : .red)
                .font(.title2)
                .frame(width: 24)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    KindBadge(text: entry.options.kindName)
                    Text(entry.title).lineLimit(1).truncationMode(.middle)
                }
                Text("\(entry.finishedAt.formatted(.relative(presentation: .named))) · \(entry.sourceLabel)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let message = entry.failureMessage {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .lineLimit(2)
                        .textSelection(.enabled)
                } else {
                    HStack(spacing: 6) {
                        Text(entry.outputPath)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                        if !fileExists {
                            Label("File missing", systemImage: "questionmark.folder")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.orange)
                                .fixedSize()
                                .accessibilityIdentifier("history.fileMissing")
                        }
                    }
                    if let compression = entry.compression {
                        CompressionSummaryLabel(result: compression)
                    }
                }
            }

            Spacer(minLength: 8)

            if entry.failureMessage == nil {
                Button("Show in Finder", systemImage: "magnifyingglass.circle", action: showInFinder)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .disabled(!fileExists)
                    .help(fileExists ? "Show in Finder" : "The file is no longer there")
                    .accessibilityIdentifier("history.showInFinder")
            }
            Button("Download Again", systemImage: "arrow.clockwise.circle", action: downloadAgain)
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("Download again")
                .accessibilityIdentifier("history.downloadAgain")
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("history.\(entry.title)")
        .contextMenu {
            if entry.failureMessage == nil {
                Button("Show in Finder", action: showInFinder).disabled(!fileExists)
            }
            Button("Download Again", action: downloadAgain)
            if let command = entry.commandLine {
                Button("Copy Command") { copy(command) }
            }
            Button("Copy Path") { copy(entry.outputPath) }
            Divider()
            Button("Remove from History", action: remove)
        }
    }

    private func showInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([entry.outputURL])
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

/// Load/save problems with the history file, shown above the list.
struct HistoryNotices: View {
    let store: HistoryStore

    var body: some View {
        if let message = store.loadError ?? store.saveError {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
                Text(message).font(.callout).textSelection(.enabled)
                Spacer()
                if store.loadError != nil {
                    Button("Dismiss") { store.dismissLoadError() }.controlSize(.small)
                }
            }
            .padding(8)
            .background(.yellow.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            .padding(.horizontal, 12)
            .padding(.bottom, 6)
            .accessibilityIdentifier("history.notice")
        }
    }
}
