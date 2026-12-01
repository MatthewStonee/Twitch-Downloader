import Darwin
import Foundation

/// Per-job VOD segment caches: `$TMPDIR/TwitchDownloaderJobs/<pid>/<job id>`.
///
/// Every app process gets its own `<pid>` folder, so the launch sweep can tell a crashed
/// run's leftovers from the live cache of another running instance (for example the unit-test
/// host that `xcodebuild test` launches while a real download is going).
nonisolated enum JobTempFolders {

    /// The folder shared by all app processes.
    static var sharedRoot: URL {
        FileManager.default.temporaryDirectory.appending(path: "TwitchDownloaderJobs", directoryHint: .isDirectory)
    }

    /// This process's folder; jobs create their own subfolders below it.
    static func processRoot(in shared: URL = sharedRoot, pid: pid_t = getpid()) -> URL {
        shared.appending(path: String(pid), directoryHint: .isDirectory)
    }

    struct Entry: Equatable, Sendable {
        var url: URL
        var modified: Date?
    }

    /// Entries under the shared folder that belong to no running process.
    ///
    /// - `<pid>` folders are stale when that process is gone. Our own pid's folder is stale too:
    ///   we just launched, so it can only be a dead process's leftover with a reused pid.
    /// - Anything else predates per-process folders (an older build kept job folders directly
    ///   under the shared folder). It goes once it is older than `legacyMaxAge`, so an older
    ///   build that is still downloading keeps its cache.
    static func staleEntries(_ entries: [Entry], ownPID: pid_t, now: Date,
                             legacyMaxAge: TimeInterval = 24 * 60 * 60,
                             isAlive: (pid_t) -> Bool) -> [URL] {
        entries.filter { entry in
            if let pid = pid_t(entry.url.lastPathComponent), pid > 0 {
                return pid == ownPID || !isAlive(pid)
            }
            guard let modified = entry.modified else { return true }
            return now.timeIntervalSince(modified) > legacyMaxAge
        }.map(\.url)
    }

    /// Deletes stale entries under `shared`. Never throws: a sweep that fails just leaves files behind.
    static func sweep(shared: URL = sharedRoot, ownPID: pid_t = getpid(), now: Date = Date(),
                      isAlive: (pid_t) -> Bool = isProcessAlive) {
        let fileManager = FileManager.default
        guard let urls = try? fileManager.contentsOfDirectory(
            at: shared, includingPropertiesForKeys: [.contentModificationDateKey], options: []
        ) else { return }
        let entries = urls.map { url in
            Entry(url: url, modified: try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
        }
        for url in staleEntries(entries, ownPID: ownPID, now: now, isAlive: isAlive) {
            try? fileManager.removeItem(at: url)
        }
    }

    /// `kill(pid, 0)` succeeds for our own processes; EPERM means it exists but isn't ours.
    static func isProcessAlive(_ pid: pid_t) -> Bool {
        kill(pid, 0) == 0 || errno == EPERM
    }
}
