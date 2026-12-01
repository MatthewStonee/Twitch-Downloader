import Foundation
import Observation

/// Which list the bottom panel shows.
enum BottomPanel: String, Hashable {
    case queue, history
}

/// Shared services for the whole app: settings store, binary lookup, the job queue and
/// the `info` fetcher. In UI-test mode (`-UITestMode`) everything is stubbed so tests
/// never touch the network, the real CLI or the user's settings.
@Observable
final class AppEnvironment {
    let defaults: UserDefaults
    let locator: BinaryLocator
    let queue: JobQueue
    let history: HistoryStore
    let infoFetcher: InfoFetcher
    let isUITesting: Bool
    /// Queue or History in the bottom panel (⌘Y shows History).
    var bottomPanel: BottomPanel = .queue

    var isActivityExpanded = false

    func showHistory() {
        bottomPanel = .history
        isActivityExpanded = true
    }

    private init(defaults: UserDefaults, runner: any CommandRunner, locator: BinaryLocator,
                 history: HistoryStore, isUITesting: Bool, files: JobFiles = .live) {
        self.defaults = defaults
        self.locator = locator
        self.history = history
        self.isUITesting = isUITesting
        self.infoFetcher = InfoFetcher(runner: runner)
        let settingsDefaults = defaults
        self.queue = JobQueue(runner: runner, makeContext: { options in
            try Self.makeContext(for: options, settings: AppSettings(defaults: settingsDefaults), locator: locator)
        }, files: files)
        history.load()
        queue.onJobFinished = { [weak history] job in history?.record(job) }
    }

    static func make(arguments: [String] = ProcessInfo.processInfo.arguments) -> AppEnvironment {
        arguments.contains("-UITestMode") ? uiTesting() : live()
    }

    static func live() -> AppEnvironment {
        // The queue is in-memory, so caches of processes that are gone (crash, force quit)
        // can go. Other running instances keep theirs; see `JobTempFolders`.
        JobTempFolders.sweep()
        return AppEnvironment(defaults: .standard, runner: ProcessCommandRunner(), locator: .live,
                              history: HistoryStore(fileURL: HistoryStore.defaultFileURL), isUITesting: false)
    }

    /// Per-job VOD segment caches live here; see `JobContext.jobTempRoot`.
    nonisolated static var jobTempRoot: URL { JobTempFolders.processRoot() }

    static func uiTesting() -> AppEnvironment {
        let suite = "TwitchDownloader.UITests"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defaults.set(FileManager.default.temporaryDirectory.appending(path: "TwitchDownloaderUITests").path(percentEncoded: false),
                     forKey: SettingsKey.outputFolder)
        let locator = BinaryLocator(isExecutable: { _ in true }, projectBinDirectory: nil,
                                    homeDirectory: URL(fileURLWithPath: "/tmp"))
        // A fresh, throwaway history per UI-test launch.
        let historyURL = FileManager.default.temporaryDirectory
            .appending(path: "TwitchDownloaderUITests/history.json")
        try? FileManager.default.removeItem(at: historyURL)
        // The stub "writes" downloads into memory, and the queue checks and moves them there.
        let files = InMemoryJobFiles()
        return AppEnvironment(defaults: defaults, runner: StubCommandRunner(files: files), locator: locator,
                              history: HistoryStore(fileURL: historyURL), isUITesting: true, files: files.jobFiles)
    }

    var settings: AppSettings { AppSettings(defaults: defaults) }

    /// Queues a job and brings the queue into view, so a new download is never hidden
    /// behind the History list.
    @discardableResult
    func enqueue(_ options: JobOptions, title: String) -> DownloadJob {
        bottomPanel = .queue
        return queue.enqueue(options, title: title)
    }

    func locateCLI(settingsPath: String? = nil) -> LocateResult {
        locator.locate(.cli, settingsPath: settingsPath ?? settings.cliPath)
    }

    func locateFFmpeg(settingsPath: String? = nil) -> LocateResult {
        locator.locate(.ffmpeg, settingsPath: settingsPath ?? settings.ffmpegPath)
    }

    /// Resolved when each job starts.
    private nonisolated static func makeContext(for options: JobOptions, settings: AppSettings,
                                                locator: BinaryLocator) throws -> JobContext {
        let cli = locator.locate(.cli, settingsPath: settings.cliPath)
        guard let cliURL = cli.url else { throw JobSetupError(message: cli.problem ?? "TwitchDownloaderCLI not found.") }

        var ffmpegURL: URL?
        if options.needsFFmpeg {
            let ffmpeg = locator.locate(.ffmpeg, settingsPath: settings.ffmpegPath)
            guard let url = ffmpeg.url else { throw JobSetupError(message: ffmpeg.problem ?? "ffmpeg not found.") }
            ffmpegURL = url
        }
        return JobContext(cliURL: cliURL, ffmpegURL: ffmpegURL, collision: settings.collisionPolicy,
                          workingDirectory: FileManager.default.temporaryDirectory, jobTempRoot: jobTempRoot,
                          downloadThreads: settings.downloadThreads)
    }
}
