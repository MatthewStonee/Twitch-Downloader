import Foundation
import Observation

extension HistoryEntry {
    /// An entry for a finished job, or nil if the job isn't one we keep (queued, running,
    /// cancelled).
    @MainActor
    init?(job: DownloadJob, finishedAt: Date) {
        let outcome: Outcome
        var logTail: [String]?
        switch job.status {
        case .done:
            outcome = .completed
        case .failed(let message):
            outcome = .failed(message)
            logTail = job.log.suffix(Self.logTailLimit).map(\.text)
        case .queued, .running, .cancelled:
            return nil
        }
        self.init(id: job.id, title: job.title, options: job.options,
                  outputPath: job.outputURL.path(percentEncoded: false), finishedAt: finishedAt,
                  outcome: outcome, commandLine: job.commandLine, logTail: logTail,
                  compression: job.compressionResult)
    }
}

/// Persistent download history: a versioned JSON file, newest entry first, capped at
/// `limit` entries. Every change is written atomically. An unreadable file is moved
/// aside (never overwritten) so a bad read can't wipe the user's history.
///
/// More than one instance can share the file (a Debug and a Release build, say). Each save
/// therefore re-reads it and applies only this instance's own changes since it last synced
/// (entries recorded, entries removed), instead of writing out its whole in-memory list,
/// which used to erase whatever the other instance had recorded.
@Observable
final class HistoryStore {
    private(set) var entries: [HistoryEntry] = []
    /// Set when the file couldn't be read and was set aside; shown in the History panel.
    private(set) var loadError: String?
    private(set) var saveError: String?

    let fileURL: URL
    let limit: Int
    @ObservationIgnored private let now: () -> Date
    /// True if an unreadable file couldn't be moved aside; saving would overwrite it.
    @ObservationIgnored private var savingDisabled = false
    /// This instance's changes since it last read or wrote the file.
    @ObservationIgnored private var recordedSinceSync: [HistoryEntry.ID: HistoryEntry] = [:]
    @ObservationIgnored private var removedSinceSync: Set<HistoryEntry.ID> = []

    init(fileURL: URL, limit: Int = 500, now: @escaping () -> Date = Date.init) {
        self.fileURL = fileURL
        self.limit = limit
        self.now = now
    }

    /// `~/Library/Application Support/<bundle id>/history.json`
    nonisolated static var defaultFileURL: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Application Support")
        let folder = Bundle.main.bundleIdentifier ?? "Stone.Twitch-Downloader"
        return support.appending(path: folder, directoryHint: .isDirectory).appending(path: "history.json")
    }

    func load() {
        loadError = nil
        savingDisabled = false
        recordedSinceSync = [:]
        removedSinceSync = []
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: fileURL.path(percentEncoded: false)) else {
            entries = []
            return
        }
        do {
            let decoded = try HistoryFile.decode(Data(contentsOf: fileURL))
            entries = Array(decoded.sorted { $0.finishedAt > $1.finishedAt }.prefix(limit))
        } catch {
            entries = []
            let backup = fileURL.deletingLastPathComponent()
                .appending(path: "history.corrupt-\(Self.stamp(now())).json")
            do {
                try fileManager.moveItem(at: fileURL, to: backup)
                loadError = "The download history couldn't be read (\(error.localizedDescription)). "
                    + "It was set aside as \(backup.lastPathComponent) and a new history was started."
            } catch {
                savingDisabled = true
                loadError = "The download history couldn't be read and couldn't be set aside, so history "
                    + "won't be saved this session. File: \(fileURL.path(percentEncoded: false))"
            }
        }
    }

    func record(_ job: DownloadJob) {
        guard let entry = HistoryEntry(job: job, finishedAt: now()) else { return }
        entries.removeAll { $0.id == entry.id }
        entries.insert(entry, at: 0)
        if entries.count > limit { entries.removeLast(entries.count - limit) }
        recordedSinceSync[entry.id] = entry
        removedSinceSync.remove(entry.id)
        save()
    }

    func remove(ids: Set<HistoryEntry.ID>) {
        guard !ids.isEmpty else { return }
        entries.removeAll { ids.contains($0.id) }
        ids.forEach { recordedSinceSync[$0] = nil }
        removedSinceSync.formUnion(ids)
        save()
    }

    /// Clears what this instance shows. An entry another instance records afterwards stays.
    func clear() {
        removedSinceSync.formUnion(entries.map(\.id))
        recordedSinceSync = [:]
        entries = []
        save()
    }

    func dismissLoadError() {
        loadError = nil
    }

    private func save() {
        guard !savingDisabled else { return }
        var merged = entries
        if FileManager.default.fileExists(atPath: fileURL.path(percentEncoded: false)) {
            // Another instance may have changed the file since this one last read it.
            guard let onDisk = try? HistoryFile.decode(Data(contentsOf: fileURL)) else {
                // Rewritten by a newer build, or damaged: never overwrite it. This session's
                // entries stay visible, but aren't saved.
                saveError = "The history file changed and couldn't be read, so this session's downloads "
                    + "aren't being saved to it. File: \(fileURL.path(percentEncoded: false))"
                return
            }
            let mine = Set(recordedSinceSync.keys)
            merged = onDisk.filter { !removedSinceSync.contains($0.id) && !mine.contains($0.id) }
                + recordedSinceSync.values
            merged = Array(merged.sorted { $0.finishedAt > $1.finishedAt }.prefix(limit))
        }
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try HistoryFile.encode(merged).write(to: fileURL, options: .atomic)
            entries = merged
            recordedSinceSync = [:]
            removedSinceSync = []
            saveError = nil
        } catch {
            saveError = "Couldn't save the download history: \(error.localizedDescription)"
        }
    }

    private static func stamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: date)
    }
}
