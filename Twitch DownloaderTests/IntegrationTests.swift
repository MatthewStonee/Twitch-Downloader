import AVFoundation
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

/// The file-safety and process-cleanup guarantees, checked against the real CLI, ffmpeg and
/// disk: staged outputs, Keep Both / Replace, `"` in names, cancel, quit. Opt-in like the
/// suite above (TD_INTEGRATION=1); downloads a 23 s clip and short slices of VOD 436785577.
@MainActor
@Suite("Integration: files and processes (network)",
       .enabled(if: ProcessInfo.processInfo.environment["TD_INTEGRATION"] == "1"),
       .timeLimit(.minutes(5)), .serialized)
final class RealCLIFileSafetyTests {
    let cli: URL
    let ffmpeg: URL
    let directory: URL
    let tempRoot: URL

    init() throws {
        let locator = BinaryLocator.live
        cli = try #require(locator.locate(.cli, settingsPath: ProcessInfo.processInfo.environment["TD_CLI_PATH"]).url)
        ffmpeg = try #require(locator.locate(.ffmpeg, settingsPath: nil).url)
        directory = FileManager.default.temporaryDirectory.appending(path: "td-verify-\(UUID().uuidString)", directoryHint: .isDirectory)
        tempRoot = FileManager.default.temporaryDirectory.appending(path: "td-verify-jobs-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
        try? FileManager.default.removeItem(at: tempRoot)
    }

    func makeQueue(_ collision: CollisionPolicy) -> JobQueue {
        JobQueue(runner: ProcessCommandRunner(), makeContext: { [cli, ffmpeg, tempRoot] options in
            JobContext(cliURL: cli, ffmpegURL: options.needsFFmpeg ? ffmpeg : nil, collision: collision,
                       workingDirectory: FileManager.default.temporaryDirectory, jobTempRoot: tempRoot)
        })
    }

    func url(_ name: String) -> URL { directory.appending(path: name, directoryHint: .notDirectory) }

    func clip(_ name: String) -> JobOptions {
        .clip(ClipDownloadOptions(clipSlug: IntegrationTests.clipSlug, outputURL: url(name), quality: .named("360p")))
    }

    /// A slice of the fixture VOD at its lowest quality.
    func vod(_ name: String, minutes: Double) -> JobOptions {
        .video(VideoDownloadOptions(videoID: "436785577", outputURL: url(name), quality: .worst,
                                    trimStart: 0, trimEnd: minutes * 60))
    }

    /// A file we can recognise byte for byte.
    @discardableResult
    func sentinel(_ name: String) throws -> Data {
        let data = Data(String(repeating: "ORIGINAL-\(name)-", count: 500).utf8)
        try data.write(to: url(name))
        return data
    }

    var files: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false))) ?? []).sorted()
    }

    func size(_ name: String) -> Int {
        ((try? FileManager.default.attributesOfItem(atPath: url(name).path(percentEncoded: false)))?[.size] as? Int) ?? -1
    }

    /// Processes (CLI or ffmpeg) whose command line mentions this job's staging file.
    func processes(of job: DownloadJob) -> String {
        let pgrep = Process()
        pgrep.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        pgrep.arguments = ["-fl", ".partial-" + job.id.uuidString.prefix(8).lowercased()]
        let pipe = Pipe()
        pgrep.standardOutput = pipe
        try? pgrep.run()
        pgrep.waitUntilExit()
        return String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func jobCache(_ job: DownloadJob) -> String {
        tempRoot.appending(path: job.id.uuidString).path(percentEncoded: false)
    }

    // MARK: Staged outputs

    /// A1: `"` used to split the path inside the CLI's FFmpeg argument string, so FFmpeg wrote
    /// (with -y) to the look-alike `Match Final.mp4`.
    @Test func doubleQuotesInTheNameLandAtTheRealName() async throws {
        let original = try sentinel("Match Final.mp4")
        let queue = makeQueue(.rename)
        let job = queue.enqueue(clip(#"Match "Final".mp4"#), title: "quotes")
        await queue.waitUntilIdle()

        #expect(job.status == .done, "log:\n\(job.logText)")
        #expect(job.outputURL.lastPathComponent == #"Match "Final".mp4"#)
        #expect(size(#"Match "Final".mp4"#) > 100_000)
        #expect(try Data(contentsOf: url("Match Final.mp4")) == original, "the look-alike file is untouched")
        #expect(files == [#"Match "Final".mp4"#, "Match Final.mp4"])
    }

    @Test func keepBothAddsANumberAndKeepsTheOriginal() async throws {
        let original = try sentinel("clip.mp4")
        let queue = makeQueue(.rename)
        let job = queue.enqueue(clip("clip.mp4"), title: "keep both")
        await queue.waitUntilIdle()

        #expect(job.status == .done, "log:\n\(job.logText)")
        #expect(job.outputURL.lastPathComponent == "clip (1).mp4")
        #expect(size("clip (1).mp4") > 100_000)
        #expect(try Data(contentsOf: url("clip.mp4")) == original)
        #expect(files == ["clip (1).mp4", "clip.mp4"])
    }

    @Test func replaceSwapsTheFileOnSuccess() async throws {
        try sentinel("clip.mp4")
        let queue = makeQueue(.overwrite)
        let job = queue.enqueue(clip("clip.mp4"), title: "replace")
        await queue.waitUntilIdle()

        #expect(job.status == .done, "log:\n\(job.logText)")
        #expect(job.outputURL.lastPathComponent == "clip.mp4")
        #expect(size("clip.mp4") > 100_000, "the download replaced the original")
        #expect(files == ["clip.mp4"], "no staging file left")
    }

    /// A3: the CLI truncates the file it's given as soon as it starts (verified: a 17 kB file
    /// was 0 bytes 3 s into "Fetching Video Info"), so Replace + cancel destroyed the original.
    @Test func replaceThenCancelKeepsTheOriginal() async throws {
        let original = try sentinel("vod.mp4")
        let queue = makeQueue(.overwrite)
        let job = queue.enqueue(vod("vod.mp4", minutes: 20), title: "replace + cancel")
        #expect(await eventually(timeout: .seconds(60)) { (job.progress ?? 0) >= 0.05 && job.progressPhase == "Downloading" })

        queue.cancel(job)
        await queue.waitUntilIdle()

        #expect(job.status == .cancelled, "log:\n\(job.logText)")
        #expect(try Data(contentsOf: url("vod.mp4")) == original)
        #expect(files == ["vod.mp4"])
        #expect(processes(of: job).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: jobCache(job)))
    }

    // MARK: Cancel and quit

    @Test func cancelWhileDownloadingLeavesNothing() async throws {
        let queue = makeQueue(.rename)
        let job = queue.enqueue(vod("vod.mp4", minutes: 20), title: "cancel downloading")
        #expect(await eventually(timeout: .seconds(60)) { (job.progress ?? 0) >= 0.05 && job.progressPhase == "Downloading" })
        #expect(!processes(of: job).isEmpty, "the CLI is running with the staging name")

        let start = ContinuousClock.now
        queue.cancel(job)
        await queue.waitUntilIdle()

        #expect(ContinuousClock.now - start < .seconds(5), "SIGKILL comes after 3 s at the latest")
        #expect(job.status == .cancelled, "log:\n\(job.logText)")
        #expect(files.isEmpty, "\(files)")
        #expect(processes(of: job).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: jobCache(job)))
    }

    @Test func cancelWhileFFmpegFinalizesLeavesNothing() async throws {
        let queue = makeQueue(.rename)
        let job = queue.enqueue(vod("vod.mp4", minutes: 60), title: "cancel finalizing")
        #expect(await eventually(timeout: .seconds(150)) { job.progressPhase == "Finalizing Video" },
                "log:\n\(job.logText)")
        let running = processes(of: job)

        queue.cancel(job)
        await queue.waitUntilIdle()

        #expect(job.status == .cancelled, "log:\n\(job.logText)\nprocesses at cancel:\n\(running)")
        #expect(files.isEmpty, "\(files)")
        #expect(processes(of: job).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: jobCache(job)))
    }

    /// What `AppDelegate` does on quit: no awaiting, because the app exits right after.
    @Test func quitMidDownloadStopsEverythingBeforeReturning() async throws {
        let queue = makeQueue(.rename)
        let job = queue.enqueue(vod("vod.mp4", minutes: 20), title: "quit")
        #expect(await eventually(timeout: .seconds(60)) { (job.progress ?? 0) >= 0.05 && job.progressPhase == "Downloading" })

        queue.cancelAllForTermination()

        #expect(processes(of: job).isEmpty, "processes must be gone when this returns")
        #expect(files.isEmpty, "\(files)")
        #expect(!FileManager.default.fileExists(atPath: jobCache(job)))
        await queue.waitUntilIdle()
    }

    // MARK: Compress

    /// A slice of the fixture VOD at 480p30 with Compress on (big enough that HEVC saves space).
    func compressedVOD(_ name: String, seconds: Double, quality: CompressionQuality = .balanced) -> JobOptions {
        .video(VideoDownloadOptions(videoID: "436785577", outputURL: url(name), quality: .named("480p30"),
                                    trimStart: 0, trimEnd: seconds, compression: quality))
    }

    /// The codec of the file's video track, as AVFoundation (QuickTime's framework) reads it.
    func videoCodec(_ name: String) async throws -> FourCharCode? {
        let track = try await AVURLAsset(url: url(name)).loadTracks(withMediaType: .video).first
        let format = try await track?.load(.formatDescriptions).first
        return format.map(CMFormatDescriptionGetMediaSubType)
    }

    @Test func compressedVODIsHEVCAndSmaller() async throws {
        let queue = makeQueue(.rename)
        let job = queue.enqueue(compressedVOD("vod.mp4", seconds: 30), title: "compress")
        await queue.waitUntilIdle()

        #expect(job.status == .done, "log:\n\(job.logText)")
        let result = try #require(job.compressionResult, "log:\n\(job.logText)")
        print("compressed 30 s of 480p30: \(result.summary)")
        #expect(result.compressedBytes == Int64(size("vod.mp4")), "the kept file is the compressed one")
        #expect(result.savedFraction > 0)
        #expect(try await videoCodec("vod.mp4") == kCMVideoCodecType_HEVC, "hvc1, which QuickTime plays")
        #expect(files == ["vod.mp4"], "no staging or encode file left")
        #expect(processes(of: job).isEmpty)
    }

    /// The user's choice: cancelling the optional step keeps the finished (H.264) download.
    @Test func cancelWhileCompressingKeepsTheDownload() async throws {
        let queue = makeQueue(.rename)
        let job = queue.enqueue(compressedVOD("vod.mp4", seconds: 300), title: "cancel compressing")
        #expect(await eventually(timeout: .seconds(120)) { job.isCompressing && (job.progress ?? 0) >= 0.05 },
                "log:\n\(job.logText)")
        #expect(!processes(of: job).isEmpty, "ffmpeg is reading the staging file")

        queue.cancel(job)
        await queue.waitUntilIdle()

        #expect(job.status == .done, "log:\n\(job.logText)")
        #expect(job.compressionNote == "Not compressed: cancelled")
        #expect(files == ["vod.mp4"], "\(files)")
        #expect(try await videoCodec("vod.mp4") == kCMVideoCodecType_H264, "the original download")
        #expect(processes(of: job).isEmpty)
    }

    /// Quitting while compressing: ffmpeg is stopped and the download placed before returning.
    @Test func quitWhileCompressingKeepsTheDownload() async throws {
        let queue = makeQueue(.rename)
        let job = queue.enqueue(compressedVOD("vod.mp4", seconds: 300), title: "quit compressing")
        #expect(await eventually(timeout: .seconds(120)) { job.isCompressing && (job.progress ?? 0) >= 0.05 },
                "log:\n\(job.logText)")

        queue.cancelAllForTermination()

        #expect(processes(of: job).isEmpty, "ffmpeg must be gone when this returns")
        #expect(files == ["vod.mp4"], "\(files)")
        #expect(size("vod.mp4") > 100_000)
        await queue.waitUntilIdle()
    }

    // MARK: Success means a file

    /// A9: a render whose FFmpeg fails must not end as Done. (The fake FFmpeg reads the
    /// frames and exits 1 without writing anything.)
    @Test func renderWhoseFFmpegFailsIsNotDone() async throws {
        let queue = makeQueue(.rename)
        let chat = queue.enqueue(.chatDownload(ChatDownloadOptions(id: "436785577", outputURL: url("chat.json"),
                                                                   trimStart: 30, trimEnd: 40)), title: "chat")
        await queue.waitUntilIdle()
        try #require(chat.status == .done, "log:\n\(chat.logText)")

        let fakeFFmpeg = directory.appending(path: "fake-ffmpeg")
        try "#!/bin/sh\ncat > /dev/null\nexit 1\n".write(to: fakeFFmpeg, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeFFmpeg.path(percentEncoded: false))
        let renderQueue = JobQueue(runner: ProcessCommandRunner(), makeContext: { [cli] _ in
            JobContext(cliURL: cli, ffmpegURL: fakeFFmpeg, collision: .rename,
                       workingDirectory: FileManager.default.temporaryDirectory)
        })
        let render = renderQueue.enqueue(.chatRender(ChatRenderOptions(inputURL: url("chat.json"), outputURL: url("render.mp4"),
                                                                       width: 200, height: 200)), title: "render")
        await renderQueue.waitUntilIdle()

        guard case .failed(let message) = render.status else {
            Issue.record("expected a failure, got \(render.status)\nlog:\n\(render.logText)")
            return
        }
        // Verified: the CLI exits 0 here (it ignores FFmpeg's exit status), so only the
        // queue's "no file" check catches it.
        print("render with failing ffmpeg: CLI exit \(render.exitCode.map(String.init) ?? "nil"), message: \(message)")
        #expect(!files.contains("render.mp4"))
        #expect(!files.contains { $0.contains(".partial-") })
    }
}
