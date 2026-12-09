import AppKit
import SwiftUI

/// The bottom panel: the live queue or the download history, plus an expandable log
/// (the selected job's output, or a failed history entry's saved log tail).
struct QueuePanel: View {
    let detailHeight: CGFloat
    @Environment(AppEnvironment.self) private var environment
    @State private var selection: DownloadJob.ID?
    @State private var historySelection: Set<HistoryEntry.ID> = []
    @State private var historyQuery = ""
    @State private var confirmClearHistory = false
    @State private var showLog = false

    private var queue: JobQueue { environment.queue }
    private var history: HistoryStore { environment.history }

    private var activityJob: DownloadJob? {
        queue.currentJob ?? queue.jobs.max { ($0.finishedAt ?? .distantPast) < ($1.finishedAt ?? .distantPast) }
    }

    /// The selected job, else the running one, else the newest.
    private var logJob: DownloadJob? {
        queue.jobs.first { $0.id == selection } ?? queue.currentJob ?? queue.jobs.last
    }

    /// The first selected history entry the search shows that has a saved log (failures only).
    private var logEntry: HistoryEntry? {
        let visible = HistoryEntry.visibleSelection(historySelection, in: history.entries, query: historyQuery)
        return history.entries.first { visible.contains($0.id) && $0.logTail != nil }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button {
                    if !environment.isActivityExpanded { environment.bottomPanel = .queue }
                    environment.isActivityExpanded.toggle()
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: environment.isActivityExpanded ? "chevron.down" : "chevron.right")
                            .font(.caption.weight(.semibold))
                        Text("Activity").fontWeight(.semibold)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .fixedSize()
                .accessibilityValue(environment.isActivityExpanded ? "Expanded" : "Collapsed")
                .accessibilityIdentifier("activity.disclosure")
                Divider().frame(height: 14)
                if let job = activityJob {
                    ActivitySummary(job: job)
                    if case .failed = job.status {
                        Button("View Log") {
                            selection = job.id
                            showLog = true
                            environment.bottomPanel = .queue
                            environment.isActivityExpanded = true
                        }
                        .accessibilityIdentifier("activity.viewLog")
                    }
                } else {
                    Text("No downloads yet").foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if !environment.isActivityExpanded {
                    Button("History", systemImage: "clock.arrow.circlepath") { environment.showHistory() }
                        .buttonStyle(.borderless)
                        .fixedSize()
                        .accessibilityIdentifier("activity.history")
                }
            }
            .lineLimit(1)
            .padding(.horizontal, 18)
            .frame(height: 40)

            if environment.isActivityExpanded {
                Divider()
                details.frame(height: detailHeight)
            }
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

    private var details: some View {
        @Bindable var environment = environment
        return VStack(spacing: 0) {
            HStack(spacing: 10) {
                Picker("Show", selection: $environment.bottomPanel) {
                    Text("Queue").tag(BottomPanel.queue)
                    Text("History").tag(BottomPanel.history)
                }
                .pickerStyle(.segmented)
                .tint(.controlFill)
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
                    TextField("Search history", text: $historyQuery)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 200)
                        .accessibilityIdentifier("history.search")
                    Button("Clear History…") { confirmClearHistory = true }
                        .disabled(history.entries.isEmpty)
                        .accessibilityIdentifier("history.clear")
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 5)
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
                    .accessibilityLabel(logTitle)
                    .frame(height: detailHeight * 0.40)
            } label: {
                Text(logTitle)
                    .lineLimit(1)
                    .contentShape(Rectangle())
                    .onTapGesture { showLog.toggle() }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 5)
            .accessibilityIdentifier("log.disclosure")
        }
    }

    @ViewBuilder private var queueList: some View {
        if queue.jobs.isEmpty {
            Text("No downloads in the queue").foregroundStyle(.secondary)
                .frame(maxHeight: .infinity)
        } else {
            List(queue.jobs, selection: $selection) { job in
                JobRow(job: job,
                       cancel: { queue.cancel(job) },
                       remove: { queue.remove(job) })
                    .tag(job.id)
            }
            .listStyle(.inset)
            .frame(minHeight: 32)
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

/// The live strip stays readable even when the active job's title is long.
private struct ActivitySummary: View {
    let job: DownloadJob

    var body: some View {
        HStack(spacing: 9) {
            Text(job.title)
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.middle)
            switch job.status {
            case .queued:
                Text("Waiting")
            case .running:
                Text(job.activityText)
                    .font(.caption)
                if let progress = job.progress {
                    ProgressView(value: progress)
                        .progressViewStyle(.linear)
                        .tint(.accentColor)
                        .frame(minWidth: 36, idealWidth: 92, maxWidth: 110)
                        .accessibilityHidden(true)
                    // The row's number: `progress` itself is continuous while compressing.
                    Text(ProgressPercent.whole(progress), format: .percent)
                        .monospacedDigit()
                        .fixedSize()
                        .accessibilityIdentifier("activity.percent")
                }
            case .done:
                Label(job.compressionResult.map { "Finished · \($0.shortSummary)" } ?? "Finished",
                      systemImage: "checkmark.circle")
                    .foregroundStyle(.green)
            case .failed:
                Label("Failed", systemImage: "exclamationmark.circle").foregroundStyle(.red)
            case .cancelled:
                Text("Cancelled")
            }
        }
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .contain)
    }
}

/// "Compressed to 2.4 GB from 6.2 GB (61% smaller)" under a VOD whose compressed file was kept,
/// in the queue and in history.
struct CompressionSummaryLabel: View {
    let result: CompressionResult

    var body: some View {
        Label {
            Text(result.summary).foregroundStyle(.secondary)
        } icon: {
            Image(systemName: "arrow.down.right.circle.fill").foregroundStyle(.green)
        }
        .font(.caption)
        .lineLimit(1)
        .truncationMode(.middle)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("compression.summary")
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
    @Environment(AppEnvironment.self) private var environment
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
                if job.status == .done {
                    if let result = job.compressionResult {
                        CompressionSummaryLabel(result: result)
                    } else if let note = job.compressionNote {
                        Text(note)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("job.compressionNote")
                    }
                }
            }

            Spacer(minLength: 8)
            actions
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("job.\(job.title)")
        .contextMenu {
            if canShowInFinder {
                Button("Show in Finder", action: showInFinder)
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

    private var canShowInFinder: Bool {
        environment.queue.revealableOutput(for: job) != nil
    }

    private func showInFinder() {
        if let output = environment.queue.revealableOutput(for: job) {
            NSWorkspace.shared.activateFileViewerSelecting([output])
        }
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
        case .done, .failed, .cancelled:
            if canShowInFinder {
                Button("Show in Finder", systemImage: "magnifyingglass.circle", action: showInFinder)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("Show in Finder")
                    .accessibilityIdentifier("job.showInFinder")
            }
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
