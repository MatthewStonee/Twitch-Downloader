import Foundation
import Testing
@testable import Twitch_Downloader

/// Runs the real TwitchDownloaderCLI against Twitch. Skipped unless TD_INTEGRATION=1.
///
///     TEST_RUNNER_TD_INTEGRATION=1 xcodebuild … test -only-testing:"Twitch DownloaderTests/IntegrationTests"
///
/// xcodebuild forwards TEST_RUNNER_-prefixed variables to the test process.
@MainActor
@Suite("Integration (network)", .enabled(if: ProcessInfo.processInfo.environment["TD_INTEGRATION"] == "1"),
       .timeLimit(.minutes(3)))
struct IntegrationTests {
    /// Long-lived public clip: XBOX — "Breathtaking" (E3 2019), 23 seconds.
    static let clipSlug = "BashfulHelpfulSalamanderPrimeMe"

    @Test func downloadsARealClip() async throws {
        let locator = BinaryLocator.live
        let cli = try #require(locator.locate(.cli, settingsPath: ProcessInfo.processInfo.environment["TD_CLI_PATH"]).url,
                               "TwitchDownloaderCLI not found (put it in bin/ or set TD_CLI_PATH)")
        let ffmpeg = try #require(locator.locate(.ffmpeg, settingsPath: nil).url, "ffmpeg not found")

        let directory = FileManager.default.temporaryDirectory.appending(path: "td-integration-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }

        let info = try await InfoFetcher(runner: ProcessCommandRunner()).fetch(.clip(Self.clipSlug), cliURL: cli)
        #expect(info.qualities.map(\.name).contains("360p"))

        let queue = JobQueue(runner: ProcessCommandRunner(),
                             makeContext: { _ in JobContext(cliURL: cli, ffmpegURL: ffmpeg, collision: .rename,
                                                            workingDirectory: FileManager.default.temporaryDirectory) })
        let job = queue.enqueue(.clip(ClipDownloadOptions(clipSlug: Self.clipSlug,
                                                          outputURL: directory.appending(path: "clip.mp4"),
                                                          quality: .named("360p"))),
                                title: info.title)
        await queue.waitUntilIdle()

        #expect(job.status == .done, "log:\n\(job.logText)")
        let size = try FileManager.default.attributesOfItem(atPath: job.outputURL.path(percentEncoded: false))[.size] as? Int
        #expect((size ?? 0) > 100_000)
    }
}
