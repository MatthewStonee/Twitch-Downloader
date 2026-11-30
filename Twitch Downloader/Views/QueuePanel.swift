import AppKit
import SwiftUI

/// The job list under the tabs, plus the expandable log for the selected job.
struct QueuePanel: View {
    @Environment(AppEnvironment.self) private var environment
    @State private var selection: DownloadJob.ID?
    @State private var showLog = false

    private var queue: JobQueue { environment.queue }

    /// The selected job, else the running one, else the newest.
    private var logJob: DownloadJob? {
        queue.jobs.first { $0.id == selection } ?? queue.currentJob ?? queue.jobs.last
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Queue").font(.headline)
                Spacer()
                Button("Clear Finished") { queue.clearFinished() }
                    .disabled(!queue.hasFinishedJobs)
                    .accessibilityIdentifier("queue.clearFinished")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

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

            Divider()
            DisclosureGroup(isExpanded: $showLog) {
                LogPanel(job: logJob)
                    .frame(minHeight: 100, idealHeight: 150, maxHeight: 260)
            } label: {
                Text(logJob.map { "Log — \($0.title)" } ?? "Log")
                    .lineLimit(1)
                    .contentShape(Rectangle())
                    .onTapGesture { withAnimation { showLog.toggle() } }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .accessibilityIdentifier("log.disclosure")
        }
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
                    Text(job.options.kindName)
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(.quaternary, in: Capsule())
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
