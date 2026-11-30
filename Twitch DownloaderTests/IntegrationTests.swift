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

    /// The VOD tab's "Include chat": a 20 s slice of the fixture VOD at the lowest quality,
    /// plus its chat, queued exactly as the form does it (chat first, same id and trim).
    @Test func downloadsAVODWithItsChat() async throws {
        let locator = BinaryLocator.live
        let cli = try #require(locator.locate(.cli, settingsPath: ProcessInfo.processInfo.environment["TD_CLI_PATH"]).url,
                               "TwitchDownloaderCLI not found (put it in bin/ or set TD_CLI_PATH)")
        let ffmpeg = try #require(locator.locate(.ffmpeg, settingsPath: nil).url, "ffmpeg not found")

        let directory = FileManager.default.temporaryDirectory.appending(path: "td-integration-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let tempRoot = directory.appending(path: "jobs", directoryHint: .isDirectory)

        let form = VideoForm(input: "436785577", outputPath: directory.appending(path: "E3 2019.mp4").path(percentEncoded: false),
                             quality: .worst, trimEnabled: true, trimStart: "0:30", trimEnd: "0:50")
        let options = try #require(form.validateJobs(durationSeconds: 7470, chat: CompanionChat()).value)

        let queue = JobQueue(runner: ProcessCommandRunner(),
                             makeContext: { options in JobContext(cliURL: cli, ffmpegURL: options.needsFFmpeg ? ffmpeg : nil,
                                                                  collision: .rename,
                                                                  workingDirectory: FileManager.default.temporaryDirectory,
                                                                  jobTempRoot: tempRoot, downloadThreads: 8) })
        let jobs = options.map { queue.enqueue($0, title: $0.kindName) }
        await queue.waitUntilIdle()

        let (chat, video) = (jobs[0], jobs[1])
        #expect(chat.commandLine?.contains("--threads 8") == true)
        #expect(video.commandLine?.contains("--threads 8") == true)
        #expect(chat.status == .done, "chat log:\n\(chat.logText)")
        #expect(video.status == .done, "video log:\n\(video.logText)")
        #expect(chat.outputURL.lastPathComponent == "E3 2019 - Chat.json")
        #expect(try #require(chat.finishedAt) <= (try #require(video.finishedAt)), "chat runs first")

        let chatJSON = try JSONSerialization.jsonObject(with: Data(contentsOf: chat.outputURL)) as? [String: Any]
        #expect(chatJSON?["comments"] is [Any], "a real chat JSON")
        let size = try FileManager.default.attributesOfItem(atPath: video.outputURL.path(percentEncoded: false))[.size] as? Int
        #expect((size ?? 0) > 10_000)
    }
}
