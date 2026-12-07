import Foundation
import Testing
@testable import Twitch_Downloader

/// The VOD tab's Compress option: after the CLI succeeds, ffmpeg re-encodes its staging file
/// into a second job-owned file, and whichever file is kept moves into place.
@MainActor
@Suite("JobQueue compression")
struct JobQueueCompressionTests {
    let cli = URL(fileURLWithPath: "/fake/TwitchDownloaderCLI")
    let ffmpeg = URL(fileURLWithPath: "/fake/ffmpeg")

    /// Like the real tools: the CLI writes its `--output` (`downloadSize` bytes) and ffmpeg
    /// its last argument (`encodedSize` bytes; nil writes nothing). ffmpeg writes as soon as it
    /// starts, so a cancelled encode leaves a partial file behind for the queue to delete.
    func makeQueue(_ runner: FakeCommandRunner, fs: FakeFileSystem, collision: CollisionPolicy = .rename,
                   downloadSize: Int = 1_000, encodedSize: Int? = 400) -> JobQueue {
        runner.onRun = { [ffmpeg] request in
            if request.executableURL == ffmpeg {
                if let encodedSize, let output = request.arguments.last { fs.add(output, size: encodedSize) }
            } else if let flag = request.arguments.firstIndex(of: "--output") {
                fs.add(request.arguments[flag + 1], size: downloadSize)
            }
        }
        return JobQueue(
            runner: runner,
            makeContext: { [cli, ffmpeg] _ in JobContext(cliURL: cli, ffmpegURL: ffmpeg, collision: collision) },
            files: fs.jobFiles
        )
    }

    func vod(_ compression: CompressionQuality? = .balanced) -> JobOptions {
        .video(VideoDownloadOptions(videoID: "436785577", outputURL: URL(fileURLWithPath: "/tmp/out/vod.mp4"),
                                    compression: compression))
    }

    /// The real capture of the compress step, in the order ffmpeg prints it (input dump first).
    func compressEvents() throws -> [CommandEvent] {
        try Fixture.events("ffmpeg-compress", stderrFirst: true)
    }

    func path(_ url: URL) -> String { url.path(percentEncoded: false) }

    // MARK: Success

    @Test func compressedFileReplacesTheDownload() async throws {
        let fs = FakeFileSystem()
        let runner = FakeCommandRunner(.events(try Fixture.events("videodownload")), .events(try compressEvents()))
        let queue = makeQueue(runner, fs: fs)
        let job = queue.enqueue(vod(), title: "VOD")
        await queue.waitUntilIdle()

        #expect(job.status == .done)
        #expect(job.compressionResult == CompressionResult(originalBytes: 1_000, compressedBytes: 400))
        #expect(job.compressionNote == nil)
        #expect(!job.isCompressing)
        #expect(fs.files == ["/tmp/out/vod.mp4"])
        #expect(fs.size(URL(fileURLWithPath: "/tmp/out/vod.mp4")) == 400, "the compressed file is what's kept")

        let cliArguments = try #require(runner.requests.first?.arguments)
        let staging = cliArguments[try #require(cliArguments.firstIndex(of: "--output")) + 1]
        let compress = try #require(runner.requests.last)
        #expect(compress.executableURL == ffmpeg)
        let encode = try #require(compress.arguments.last)
        #expect(encode.hasPrefix("/tmp/out/vod.compressing-") && encode.hasSuffix(".mp4"))
        #expect(compress.arguments == FFmpegArgumentBuilder.compress(input: URL(fileURLWithPath: staging),
                                                                    output: URL(fileURLWithPath: encode),
                                                                    quality: .balanced))
        #expect(fs.removed.contains(staging), "the uncompressed download is deleted")

        // One log line for the whole encode, redrawn in place; ffmpeg's input dump isn't red.
        let texts = job.log.map(\.text)
        #expect(texts.filter { $0.hasPrefix("Compressing") } == ["Compressing 100% (16.8×)"])
        #expect(texts.contains { $0.hasPrefix("$ /fake/ffmpeg -hide_banner") })
        #expect(texts.contains("\(CompressionResult(originalBytes: 1_000, compressedBytes: 400).summary)."))
        #expect(!job.log.contains { $0.isError })
        #expect(job.commandLine?.hasPrefix("/fake/TwitchDownloaderCLI videodownload") == true,
                "Copy Command stays the CLI command")
    }

    @Test func withoutCompressionNoFFmpegRuns() async throws {
        let fs = FakeFileSystem()
        let runner = FakeCommandRunner(.events([.exited(0)]))
        let queue = makeQueue(runner, fs: fs)
        let job = queue.enqueue(vod(nil), title: "VOD")
        await queue.waitUntilIdle()
        #expect(job.status == .done)
        #expect(runner.requests.count == 1)
        #expect(job.compressionResult == nil)
    }

    @Test func progressWhileCompressing() async throws {
        let fs = FakeFileSystem()
        let runner = FakeCommandRunner(.events([.exited(0)]), .hangAfter([
            .stderr("  Duration: 00:01:40.00, start: 0.000000, bitrate: 6000 kb/s"),
            .stdout("out_time_us=25000000"), .stdout("speed=5.0x"), .stdout("progress=continue"),
        ]))
        let queue = makeQueue(runner, fs: fs)
        let job = queue.enqueue(vod(), title: "VOD")
        #expect(await eventually { job.progress == 0.25 })
        #expect(job.isCompressing)
        #expect(job.progressPhase == "Compressing")
        #expect(job.statusText == "Compressing 25% (5.0×, less than a minute left)")
        queue.cancel(job)
        await queue.waitUntilIdle()
    }

    // MARK: Keeping the download

    /// The user's choice: a cancel during the optional step keeps the finished download.
    @Test func cancelDuringCompressionKeepsTheDownload() async throws {
        let fs = FakeFileSystem()
        let runner = FakeCommandRunner(.events([.exited(0)]), .hangAfter([.stdout("progress=continue")]))
        let queue = makeQueue(runner, fs: fs)
        let job = queue.enqueue(vod(), title: "VOD")
        #expect(await eventually { job.isCompressing && runner.requests.count == 2 })

        queue.cancel(job)
        #expect(job.statusText == "Stopping compression…")
        await queue.waitUntilIdle()

        #expect(runner.terminations == [runner.requests[1].id], "ffmpeg is what gets stopped")
        #expect(job.status == .done)
        #expect(job.compressionNote == "Not compressed: cancelled")
        #expect(job.compressionResult == nil)
        #expect(path(job.outputURL) == "/tmp/out/vod.mp4")
        #expect(fs.files == ["/tmp/out/vod.mp4"], "no partial encode is left")
        #expect(fs.size(URL(fileURLWithPath: "/tmp/out/vod.mp4")) == 1_000)
        #expect(job.log.contains { $0.text == "Compression cancelled; kept the uncompressed download." })
    }

    /// A cancel that arrives as the CLI finishes on its own (exit 0) skips the encode.
    @Test func cancelBetweenTheStepsSkipsCompression() async {
        let fs = FakeFileSystem()
        let runner = FakeCommandRunner(.runUntilExit([.stdout("[STATUS] - Finalizing Video 100% [4/4]")]))
        let queue = makeQueue(runner, fs: fs)
        let job = queue.enqueue(vod(), title: "VOD")
        #expect(await eventually { job.progress == 1 })

        queue.cancel(job)
        runner.exit(0)
        await queue.waitUntilIdle()

        #expect(runner.requests.count == 1, "ffmpeg never starts")
        #expect(job.status == .done)
        #expect(job.compressionNote == "Not compressed: cancelled")
        #expect(fs.files == ["/tmp/out/vod.mp4"])
    }

    @Test func anEncodeThatIsNotSmallerKeepsTheOriginal() async throws {
        let fs = FakeFileSystem()
        let runner = FakeCommandRunner(.events([.exited(0)]), .events(try compressEvents()))
        let queue = makeQueue(runner, fs: fs, encodedSize: 1_270)
        let job = queue.enqueue(vod(.high), title: "VOD")
        await queue.waitUntilIdle()

        #expect(job.status == .done)
        #expect(job.compressionResult == nil)
        #expect(job.compressionNote == "Not compressed: the compressed file wasn't smaller")
        #expect(fs.files == ["/tmp/out/vod.mp4"])
        #expect(fs.size(URL(fileURLWithPath: "/tmp/out/vod.mp4")) == 1_000)
    }

    @Test func anFFmpegFailureKeepsTheDownloadAndFails() async throws {
        let fs = FakeFileSystem()
        let runner = FakeCommandRunner(.events([.exited(0)]), .events(try Fixture.events("ffmpeg-compress-missing")))
        let queue = makeQueue(runner, fs: fs, encodedSize: nil)
        let job = queue.enqueue(vod(), title: "VOD")
        await queue.waitUntilIdle()

        #expect(job.status == .failed("Downloaded, but compression failed (Error opening input files: "
            + "No such file or directory). Kept the uncompressed file."))
        #expect(job.exitCode == 0, "the download itself succeeded")
        #expect(path(job.outputURL) == "/tmp/out/vod.mp4", "Show in Finder finds the kept file")
        #expect(fs.files == ["/tmp/out/vod.mp4"])
        #expect(job.log.filter(\.isError).count >= 3, "ffmpeg's errors are red")
    }

    @Test func anFFmpegThatWritesNothingIsAFailure() async throws {
        let fs = FakeFileSystem()
        let runner = FakeCommandRunner(.events([.exited(0)]), .events([.exited(0)]))
        let queue = makeQueue(runner, fs: fs, encodedSize: nil)
        let job = queue.enqueue(vod(), title: "VOD")
        await queue.waitUntilIdle()
        #expect(job.status == .failed("Downloaded, but compression failed (ffmpeg reported success but didn't "
            + "write the compressed file). Kept the uncompressed file."))
        #expect(fs.files == ["/tmp/out/vod.mp4"])
    }

    /// Quitting while compressing keeps the download too, synchronously (the app is exiting).
    @Test func quitDuringCompressionPlacesTheDownload() async {
        let fs = FakeFileSystem()
        let runner = FakeCommandRunner(.events([.exited(0)]), .hangAfter([.stdout("progress=continue")]))
        let queue = makeQueue(runner, fs: fs)
        let job = queue.enqueue(vod(), title: "VOD")
        #expect(await eventually { job.isCompressing && runner.requests.count == 2 })

        queue.cancelAllForTermination()
        #expect(runner.terminateAllCalls == 1)
        #expect(fs.files == ["/tmp/out/vod.mp4"], "placed and the encode deleted before returning")
        #expect(fs.size(URL(fileURLWithPath: "/tmp/out/vod.mp4")) == 1_000)

        await queue.waitUntilIdle()
        #expect(job.status == .cancelled, "interrupted by quitting, so not recorded in history")
        #expect(fs.files == ["/tmp/out/vod.mp4"], "the job's own post-run handling leaves the files alone")
    }

    // MARK: Collision policies

    @Test func keepBothNumbersTheCompressedFile() async throws {
        let fs = FakeFileSystem()
        fs.add("/tmp/out/vod.mp4", size: 5)
        let runner = FakeCommandRunner(.events([.exited(0)]), .events(try compressEvents()))
        let queue = makeQueue(runner, fs: fs)
        let job = queue.enqueue(vod(), title: "VOD")
        await queue.waitUntilIdle()

        #expect(path(job.outputURL) == "/tmp/out/vod (1).mp4")
        #expect(fs.files == ["/tmp/out/vod (1).mp4", "/tmp/out/vod.mp4"])
        #expect(fs.size(URL(fileURLWithPath: "/tmp/out/vod.mp4")) == 5, "the older file is untouched")
        #expect(fs.size(URL(fileURLWithPath: "/tmp/out/vod (1).mp4")) == 400)
    }

    @Test func replaceSwapsInTheCompressedFile() async throws {
        let fs = FakeFileSystem()
        fs.add("/tmp/out/vod.mp4", size: 5)
        let runner = FakeCommandRunner(.events([.exited(0)]), .events(try compressEvents()))
        let queue = makeQueue(runner, fs: fs, collision: .overwrite)
        let job = queue.enqueue(vod(), title: "VOD")
        await queue.waitUntilIdle()

        #expect(job.status == .done)
        #expect(fs.replaced == ["/tmp/out/vod.mp4"])
        #expect(fs.files == ["/tmp/out/vod.mp4"])
        #expect(fs.size(URL(fileURLWithPath: "/tmp/out/vod.mp4")) == 400)
    }

    @Test func replaceAndCancelDuringCompressionStillKeepTheOriginalUntilTheEnd() async throws {
        let fs = FakeFileSystem()
        fs.add("/tmp/out/vod.mp4", size: 5)
        let runner = FakeCommandRunner(.events([.exited(0)]), .hangAfter([.stdout("progress=continue")]))
        let queue = makeQueue(runner, fs: fs, collision: .overwrite)
        let job = queue.enqueue(vod(), title: "VOD")
        #expect(await eventually { job.isCompressing && runner.requests.count == 2 })
        #expect(fs.size(URL(fileURLWithPath: "/tmp/out/vod.mp4")) == 5, "nothing at the destination yet")

        queue.cancel(job)
        await queue.waitUntilIdle()
        #expect(job.status == .done)
        #expect(fs.files == ["/tmp/out/vod.mp4"])
        #expect(fs.size(URL(fileURLWithPath: "/tmp/out/vod.mp4")) == 1_000, "the kept download replaced it")
    }

    // MARK: History

    @Test func historyKeepsTheSavings() async throws {
        let fs = FakeFileSystem()
        let runner = FakeCommandRunner(.events([.exited(0)]), .events(try compressEvents()))
        let queue = makeQueue(runner, fs: fs)
        let job = queue.enqueue(vod(), title: "VOD")
        await queue.waitUntilIdle()

        let entry = try #require(HistoryEntry(job: job, finishedAt: Date()))
        #expect(entry.compression == CompressionResult(originalBytes: 1_000, compressedBytes: 400))
        #expect(entry.options == vod(), "Download Again compresses again")
    }
}
