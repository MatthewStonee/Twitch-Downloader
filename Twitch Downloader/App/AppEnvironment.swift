import Foundation
import Observation

/// Shared services for the whole app: settings store, binary lookup, the job queue and
/// the `info` fetcher. In UI-test mode (`-UITestMode`) everything is stubbed so tests
/// never touch the network, the real CLI or the user's settings.
@Observable
final class AppEnvironment {
    let defaults: UserDefaults
    let locator: BinaryLocator
    let queue: JobQueue
    let infoFetcher: InfoFetcher
    let isUITesting: Bool

    private init(defaults: UserDefaults, runner: any CommandRunner, locator: BinaryLocator, isUITesting: Bool) {
        self.defaults = defaults
        self.locator = locator
        self.isUITesting = isUITesting
        self.infoFetcher = InfoFetcher(runner: runner)
        let settingsDefaults = defaults
        self.queue = JobQueue(runner: runner) { options in
            try Self.makeContext(for: options, settings: AppSettings(defaults: settingsDefaults), locator: locator)
        }
    }

    static func make(arguments: [String] = ProcessInfo.processInfo.arguments) -> AppEnvironment {
        arguments.contains("-UITestMode") ? uiTesting() : live()
    }

    static func live() -> AppEnvironment {
        AppEnvironment(defaults: .standard, runner: ProcessCommandRunner(), locator: .live, isUITesting: false)
    }

    static func uiTesting() -> AppEnvironment {
        let suite = "TwitchDownloader.UITests"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defaults.set(FileManager.default.temporaryDirectory.appending(path: "TwitchDownloaderUITests").path(percentEncoded: false),
                     forKey: SettingsKey.outputFolder)
        let locator = BinaryLocator(isExecutable: { _ in true }, projectBinDirectory: nil,
                                    homeDirectory: URL(fileURLWithPath: "/tmp"))
        return AppEnvironment(defaults: defaults, runner: StubCommandRunner(), locator: locator, isUITesting: true)
    }

    var settings: AppSettings { AppSettings(defaults: defaults) }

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
        let temp = FileManager.default.temporaryDirectory
        return JobContext(cliURL: cliURL, ffmpegURL: ffmpegURL, collision: settings.collisionPolicy,
                          workingDirectory: temp, jobTempRoot: temp.appending(path: "TwitchDownloaderJobs"))
    }
}
