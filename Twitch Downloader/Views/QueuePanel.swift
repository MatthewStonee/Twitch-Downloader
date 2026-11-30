import AppKit
import SwiftUI

/// The bottom panel: the live queue or the download history, plus an expandable log
/// (the selected job's output, or a failed history entry's saved log tail).
struct QueuePanel: View {
    @Environment(AppEnvironment.self) private var environment
    @State private var selection: DownloadJob.ID?
    @State private var historySelection: Set<HistoryEntry.ID> = []
    @State private var historyQuery = ""
    @State private var confirmClearHistory = false
    @State private var showLog = false

    private var queue: JobQueue { environment.queue }
    private var history: HistoryStore { environment.history }

    /// The selected job, else the running one, else the newest.
    private var logJob: DownloadJob? {
        queue.jobs.first { $0.id == selection } ?? queue.currentJob ?? queue.jobs.last
    }

    /// The first selected history entry that has a saved log (failures only).
    private var logEntry: HistoryEntry? {
        history.entries.first { historySelection.contains($0.id) && $0.logTail != nil }
    }

    var body: some View {
        @Bindable var environment = environment
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Picker("Show", selection: $environment.bottomPanel) {
                    Text("Queue").tag(BottomPanel.queue)
                    Text("History").tag(BottomPanel.history)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .accessibilityIdentifier("panel.mode")

                Spacer()

                switch environment.bottomPanel {
                case .queue:
                    Button("Clear Finished") { queue.clearFinished() }
                        .disabled(!queue.hasFinishedJobs)
                        .accessibilityIdentifier("queue.clearFinished")
                case .history:
                    HStack(spacing: 4) {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        TextField("Search history", text: $historyQuery)
                            .textFieldStyle(.plain)
                            .accessibilityIdentifier("history.search")
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 6))
                    .frame(maxWidth: 220)
                    Button("Clear History…") { confirmClearHistory = true }
                        .disabled(history.entries.isEmpty)
                        .accessibilityIdentifier("history.clear")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            switch environment.bottomPanel {
            case .queue:
                queueList
            case .history:
                HistoryNotices(store: history)
                HistoryList(selection: $historySelection, query: historyQuery)
            }

            Divider()
            DisclosureGroup(isExpanded: $showLog) {
                LogPanel(lines: logLines, placeholder: logPlaceholder)
                    .frame(minHeight: 100, idealHeight: 150, maxHeight: 260)
            } label: {
                Text(logTitle)
                    .lineLimit(1)
                    .contentShape(Rectangle())
                    .onTapGesture { withAnimation { showLog.toggle() } }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .accessibilityIdentifier("log.disclosure")
        }
        .confirmationDialog("Clear download history?", isPresented: $confirmClearHistory) {
            Button("Clear History", role: .destructive) {
                history.clear()
                historySelection = []
            }
        } message: {
            Text("This removes all \(history.entries.count) entries from the list. Downloaded files are not deleted.")
        }
    }

    @ViewBuilder private var queueList: some View {
        if queue.jobs.isEmpty {
            ContentUnavailableView("No Downloads", systemImage: "arrow.down.circle",
                                   description: Text("Jobs you start appear here."))
                .frame(maxHeight: .infinity)
        } else {
            List(queue.jobs, selection: $selection) { job in
                JobRow(job: job,
                       cancel: { queue.cancel(job) },
                       remove: { queue.remove(job) })
                    .tag(job.id)
            }
            .listStyle(.inset)
            .frame(minHeight: 90)
            .accessibilityIdentifier("queue.list")
        }
    }

    // MARK: Log

    private var logLines: [DownloadJob.LogLine] {
        switch environment.bottomPanel {
        case .queue:
            return logJob?.log ?? []
        case .history:
            guard let tail = logEntry?.logTail else { return [] }
            return tail.enumerated().map { index, text in
                let isError: Bool = switch ProgressParser.parse(text) {
                case .error, .crash: true
                default: index == tail.count - 1 // the failure message
                }
                return DownloadJob.LogLine(id: index, text: text, isError: isError)
            }
        }
    }

    private var logTitle: String {
        switch environment.bottomPanel {
        case .queue: logJob.map { "Log — \($0.title)" } ?? "Log"
        case .history: logEntry.map { "Saved log — \($0.title)" } ?? "Log"
        }
    }

    private var logPlaceholder: String {
        switch environment.bottomPanel {
        case .queue: "No output yet."
        case .history: "Select a failed download to see its saved log."
        }
    }
}

/// Small capsule with the job kind ("VOD", "Clip", "Chat", "Render").
struct KindBadge: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(.quaternary, in: Capsule())
    }
}

struct JobRow: View {
    let job: DownloadJob
    var cancel: () -> Void
    var remove: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            statusIcon
                .font(.title2)
                .frame(width: 24)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    KindBadge(text: job.options.kindName)
                    Text(job.title).lineLimit(1).truncationMode(.middle)
                }
                if job.status == .running {
                    if let progress = job.progress {
                        ProgressView(value: progress)
                    } else {
                        ProgressView().progressViewStyle(.linear)
                    }
                }
                Text(statusLine)
                    .font(.caption)
                    .foregroundStyle(isFailed ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                    .lineLimit(2)
                    .textSelection(.enabled)
            }

            Spacer(minLength: 8)
            actions
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("job.\(job.title)")
        .contextMenu {
            if job.status == .done {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([job.outputURL]) }
            }
            if let command = job.commandLine {
                Button("Copy Command") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(command, forType: .string)
                }
            }
            Divider()
            if job.status.isFinished {
                Button("Remove", action: remove)
            } else {
                Button("Cancel", action: cancel)
            }
        }
    }

    private var isFailed: Bool {
        if case .failed = job.status { return true }
        return false
    }

    private var statusLine: String {
        switch job.status {
        case .queued: "Waiting…"
        case .running: job.statusText
        case .done: "Saved to \(job.outputURL.path(percentEncoded: false))"
        case .failed(let message): message
        case .cancelled: "Cancelled"
        }
    }

    @ViewBuilder private var statusIcon: some View {
        switch job.status {
        case .queued: Image(systemName: "clock").foregroundStyle(.secondary)
        case .running: Image(systemName: "arrow.down.circle").foregroundStyle(.tint)
        case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed: Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
        case .cancelled: Image(systemName: "minus.circle").foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var actions: some View {
        switch job.status {
        case .queued, .running:
            Button("Cancel", systemImage: "xmark.circle", action: cancel)
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("Cancel")
                .accessibilityIdentifier("job.cancel")
        case .done:
            Button("Show in Finder", systemImage: "magnifyingglass.circle") {
                NSWorkspace.shared.activateFileViewerSelecting([job.outputURL])
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .help("Show in Finder")
            .accessibilityIdentifier("job.showInFinder")
            removeButton
        case .failed, .cancelled:
            removeButton
        }
    }

    private var removeButton: some View {
        Button("Remove", systemImage: "trash", action: remove)
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .help("Remove from list")
            .accessibilityIdentifier("job.remove")
    }
}
