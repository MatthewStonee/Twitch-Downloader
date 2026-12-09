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

    /// The CLI's staging file (the finished download) and ffmpeg's encode, for `vod()`.
    func staging(_ job: DownloadJob) -> String {
        path(FileNamer.stagingURL(for: URL(fileURLWithPath: "/tmp/out/vod.mp4"), jobID: job.id))
    }
    func encode(_ job: DownloadJob) -> String {
        path(FileNamer.stagingURL(for: URL(fileURLWithPath: "/tmp/out/vod.mp4"), jobID: job.id, tag: "compressing"))
    }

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

    /// ffmpeg keeps printing while it stops (a last progress block and `progress=end`). The job
    /// still reads "Stopping compression…", in the row and the activity strip, until it exits.
    @Test func stoppingCompressionStaysVisibleUntilFFmpegExits() async throws {
        let fs = FakeFileSystem()
        let runner = FakeCommandRunner(.events([.exited(0)]), .runUntilExit([
            .stderr("  Duration: 00:01:40.00, start: 0.000000, bitrate: 6000 kb/s"),
            .stdout("out_time_us=25000000"), .stdout("speed=5.0x"), .stdout("progress=continue"),
        ]))
        let queue = makeQueue(runner, fs: fs)
        let job = queue.enqueue(vod(), title: "VOD")
        #expect(await eventually { job.progress == 0.25 })
        #expect(job.activityText == "Compressing")

        queue.cancel(job)
        runner.emit([.stdout("out_time_us=26000000"), .stdout("speed=5.0x"), .stdout("progress=end")])
        #expect(await eventually { job.log.contains { $0.text.hasPrefix("Compressing 26%") } },
                "the late output is still logged")
        #expect(job.statusText == "Stopping compression…", "the queue row")
        #expect(job.activityText == "Stopping compression…", "the activity strip")
        #expect(job.progress == nil)
        #expect(job.status == .running)

        runner.exit(255)
        await queue.waitUntilIdle()
        #expect(job.status == .done)
        #expect(job.compressionNote == "Not compressed: cancelled")
        #expect(fs.files == ["/tmp/out/vod.mp4"], "the original is saved; the partial encode is gone")
        #expect(fs.size(URL(fileURLWithPath: "/tmp/out/vod.mp4")) == 1_000)
    }

    /// The CLI's own status lines after a cancel don't hide "Cancelling…" either.
    @Test func cancellingStaysVisibleThroughLateStatusLines() async {
        let fs = FakeFileSystem()
        let runner = FakeCommandRunner(.runUntilExit([.stdout("[STATUS] - Downloading 3% [2/4]")]))
        let queue = makeQueue(runner, fs: fs)
        let job = queue.enqueue(vod(nil), title: "VOD")
        #expect(await eventually { job.progress == 0.03 })
        queue.cancel(job)
        runner.emit([.stdout("[STATUS] - Downloading 4% [2/4]"), .stdout("[STATUS] - Finalizing Video [4/4]")])
        #expect(await eventually { job.log.contains { $0.text.contains("Finalizing Video") } })
        #expect(job.activityText == "Cancelling…")
        runner.exit(143)
        await queue.waitUntilIdle()
        #expect(job.status == .cancelled)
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
            + "No such file or directory). Saved the uncompressed file to /tmp/out/vod.mp4."))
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
            + "write the compressed file). Saved the uncompressed file to /tmp/out/vod.mp4."))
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

    // MARK: File operations that fail

    func bytes(_ fs: FakeFileSystem, _ path: String) -> Int? { fs.size(URL(fileURLWithPath: path)) }

    /// The compressed file is in place, but the download can't be deleted: no savings are claimed
    /// while it still takes the space, and the job says exactly where it is.
    @Test func aDownloadThatCannotBeDeletedIsReportedWithItsPath() async throws {
        let fs = FakeFileSystem()
        let runner = FakeCommandRunner(.events([.exited(0)]), .events(try compressEvents()))
        let queue = makeQueue(runner, fs: fs)
        let job = queue.enqueue(vod(), title: "VOD")
        let staging = staging(job)
        fs.block(staging)
        await queue.waitUntilIdle()

        #expect(job.status == .failed("Saved the compressed file to /tmp/out/vod.mp4, but couldn't remove the "
            + "uncompressed download at \(staging) (the file is locked). Delete it to free up the space."))
        #expect(job.exitCode == 0, "the download and the encode both worked")
        #expect(job.compressionResult == nil, "no savings while the download is still there")
        #expect(path(job.outputURL) == "/tmp/out/vod.mp4", "points at the usable file")
        #expect(queue.revealableOutput(for: job) == job.outputURL)
        #expect(Set(fs.files) == ["/tmp/out/vod.mp4", staging])
        #expect(bytes(fs, "/tmp/out/vod.mp4") == 400)
        #expect(bytes(fs, staging) == 1_000)
        #expect(!job.log.contains { $0.text.hasPrefix("Compressed to") }, "no savings in the log either")

        let entry = try #require(HistoryEntry(job: job, finishedAt: Date()))
        #expect(entry.failureMessage == job.statusText)
        #expect(entry.outputPath == "/tmp/out/vod.mp4")
        #expect(entry.compression == nil)

        try fs.remove(job.outputURL)
        #expect(queue.revealableOutput(for: job) == nil, "the file was removed from disk")
    }

    @Test func anEncodeThatIsNotSmallerAndCannotBeDeletedIsReported() async throws {
        let fs = FakeFileSystem()
        let runner = FakeCommandRunner(.events([.exited(0)]), .events(try compressEvents()))
        let queue = makeQueue(runner, fs: fs, encodedSize: 1_270)
        let job = queue.enqueue(vod(), title: "VOD")
        let encode = encode(job)
        fs.block(encode)
        await queue.waitUntilIdle()

        #expect(job.status == .failed("Saved to /tmp/out/vod.mp4, but couldn't remove the unused compressed file "
            + "at \(encode) (the file is locked)."))
        #expect(bytes(fs, "/tmp/out/vod.mp4") == 1_000, "the original is saved")
        #expect(Set(fs.files) == ["/tmp/out/vod.mp4", encode])
    }

    /// Both problems are kept: the encode failed, and its partial file couldn't be deleted.
    @Test func aFailedEncodeThatCannotBeDeletedKeepsBothReasons() async throws {
        let fs = FakeFileSystem()
        let runner = FakeCommandRunner(.events([.exited(0)]), .events(try Fixture.events("ffmpeg-compress-missing")))
        let queue = makeQueue(runner, fs: fs, encodedSize: 10)
        let job = queue.enqueue(vod(), title: "VOD")
        let encode = encode(job)
        fs.block(encode)
        await queue.waitUntilIdle()

        #expect(job.status == .failed("Downloaded, but compression failed (Error opening input files: No such file "
            + "or directory). Saved the uncompressed file to /tmp/out/vod.mp4, but couldn't remove the partial "
            + "compressed file at \(encode) (the file is locked)."))
        #expect(bytes(fs, "/tmp/out/vod.mp4") == 1_000)
    }

    /// Replace can't swap the compressed file in (the old file is locked): nothing at the
    /// destination changes, and both the encode and the download stay, at paths the job names.
    @Test func aLockedReplaceDestinationKeepsBothFiles() async throws {
        let fs = FakeFileSystem()
        fs.add("/tmp/out/vod.mp4", size: 5)
        fs.block("/tmp/out/vod.mp4")
        let runner = FakeCommandRunner(.events([.exited(0)]), .events(try compressEvents()))
        let queue = makeQueue(runner, fs: fs, collision: .overwrite)
        let job = queue.enqueue(vod(), title: "VOD")
        let (staging, encode) = (staging(job), encode(job))
        await queue.waitUntilIdle()

        #expect(job.status == .failed("Downloaded and compressed, but couldn't move the compressed file into place "
            + "(the file is locked). It's at \(encode). Kept the uncompressed download at \(staging)."))
        #expect(path(job.outputURL) == encode)
        #expect(Set(fs.files) == ["/tmp/out/vod.mp4", staging, encode])
        #expect(bytes(fs, "/tmp/out/vod.mp4") == 5, "the existing file is untouched")
        #expect(bytes(fs, encode) == 400)
        #expect(bytes(fs, staging) == 1_000)
        #expect(job.compressionResult == nil)
    }

    @Test(arguments: [CollisionPolicy.rename, .overwrite])
    func failedPlacementKeepsTheLargerEncode(_ collision: CollisionPolicy) async throws {
        let fs = FakeFileSystem()
        let destination = "/tmp/out/vod.mp4"
        fs.add(destination, size: 5)
        fs.block(collision == .rename ? "/tmp/out/vod (1).mp4" : destination)
        let runner = FakeCommandRunner(.events([.exited(0)]), .events([.exited(0)]))
        let queue = makeQueue(runner, fs: fs, collision: collision, encodedSize: 1_270)
        let job = queue.enqueue(vod(), title: "VOD")
        let (staging, encode) = (staging(job), encode(job))
        await queue.waitUntilIdle()

        #expect(job.status == .failed("Downloaded, but couldn't move it into place (the file is locked). "
            + "It's at \(staging). Kept the unused compressed file at \(encode)."))
        #expect(Set(fs.files) == [destination, staging, encode])
        #expect(bytes(fs, destination) == 5)
        #expect(bytes(fs, staging) == 1_000)
        #expect(bytes(fs, encode) == 1_270)
        #expect(fs.removed.isEmpty)
        let entry = try #require(HistoryEntry(job: job, finishedAt: Date()))
        #expect(entry.outputPath == staging)
        #expect(entry.failureMessage == job.statusText)
        #expect(entry.compression == nil)
    }

    @Test func aLockedReplaceDestinationAfterACancelKeepsTheDownload() async throws {
        let fs = FakeFileSystem()
        fs.add("/tmp/out/vod.mp4", size: 5)
        fs.block("/tmp/out/vod.mp4")
        let runner = FakeCommandRunner(.events([.exited(0)]), .hangAfter([.stdout("progress=continue")]))
        let queue = makeQueue(runner, fs: fs, collision: .overwrite)
        let job = queue.enqueue(vod(), title: "VOD")
        #expect(await eventually { job.isCompressing && runner.requests.count == 2 })
        queue.cancel(job)
        await queue.waitUntilIdle()

        let staging = staging(job)
        let encode = encode(job)
        #expect(job.status == .failed("Downloaded, but couldn't move it into place (the file is locked). "
            + "It's at \(staging). Kept the partial compressed file at \(encode)."))
        #expect(path(job.outputURL) == staging)
        #expect(Set(fs.files) == ["/tmp/out/vod.mp4", staging, encode])
        #expect(bytes(fs, staging) == 1_000)
    }

    // MARK: Quitting with files that won't move

    /// The real flow: quit, the destination is locked, the user frees it and retries.
    @Test func quitWithALockedDestinationRetriesUntilTheDownloadIsPlaced() async {
        let fs = FakeFileSystem()
        fs.add("/tmp/out/vod.mp4", size: 5)
        fs.block("/tmp/out/vod.mp4")
        let runner = FakeCommandRunner(.events([.exited(0)]), .hangAfter([.stdout("progress=continue")]))
        let queue = makeQueue(runner, fs: fs, collision: .overwrite)
        let job = queue.enqueue(vod(), title: "VOD")
        #expect(await eventually { job.isCompressing && runner.requests.count == 2 })
        let (staging, encode) = (staging(job), encode(job))

        var asked: [[String]] = []
        let quits = queue.stopForQuit { problems in
            asked.append(problems)
            #expect(bytes(fs, encode) == 400, "keep the encode until placement succeeds")
            fs.unblock("/tmp/out/vod.mp4") // the user closes whatever held it
            return .retry
        }

        #expect(quits)
        #expect(asked == [["Couldn't move the download into place (the file is locked). It's at \(staging).",
                           "Kept the partial compressed file at \(encode)."]])
        #expect(fs.files == ["/tmp/out/vod.mp4"], "the retry places the download and removes the encode")
        #expect(bytes(fs, "/tmp/out/vod.mp4") == 1_000)
        #expect(fs.replaced == ["/tmp/out/vod.mp4"])

        await queue.waitUntilIdle()
        #expect(job.status == .cancelled, "interrupted by quitting, so not recorded in history")
        #expect(fs.files == ["/tmp/out/vod.mp4"])
    }

    /// Keep Both already placed the download as "vod (1).mp4"; only the encode's deletion fails.
    /// Retrying must not place it again (as "vod (2).mp4").
    @Test func retryingAfterKeepBothNeverMakesASecondCopy() async {
        let fs = FakeFileSystem()
        fs.add("/tmp/out/vod.mp4", size: 5)
        let runner = FakeCommandRunner(.events([.exited(0)]), .hangAfter([.stdout("progress=continue")]))
        let queue = makeQueue(runner, fs: fs)
        let job = queue.enqueue(vod(), title: "VOD")
        #expect(await eventually { job.isCompressing && runner.requests.count == 2 })
        let encode = encode(job)
        fs.block(encode)

        var attempts = 0
        let quits = queue.stopForQuit { problems in
            attempts += 1
            #expect(problems == ["Saved the uncompressed file to /tmp/out/vod (1).mp4, but couldn't remove "
                + "the partial compressed file at \(encode) (the file is locked)."])
            if attempts == 2 { fs.unblock(encode) }
            return .retry
        }

        #expect(quits)
        #expect(attempts == 2)
        #expect(fs.files == ["/tmp/out/vod (1).mp4", "/tmp/out/vod.mp4"])
        #expect(fs.moved.count == 1, "placed once: \(fs.moved)")
        #expect(path(job.outputURL) == "/tmp/out/vod (1).mp4")
    }

    @Test func quitWithAMissingDownloadKeepsTheRemainingEncode() async throws {
        let fs = FakeFileSystem()
        let runner = FakeCommandRunner(.events([.exited(0)]), .hangAfter([.stdout("progress=continue")]))
        let queue = makeQueue(runner, fs: fs)
        let job = queue.enqueue(vod(), title: "VOD")
        try #require(await eventually { job.isCompressing && runner.requests.count == 2 })
        let (staging, encode) = (staging(job), encode(job))
        try fs.remove(URL(fileURLWithPath: staging))

        var asked: [String] = []
        #expect(!queue.stopForQuit { problems in
            asked = problems
            return .stayOpen
        })
        await queue.waitUntilIdle()

        #expect(asked == ["Couldn't find a non-empty download at \(staging).",
                          "Kept the partial compressed file at \(encode)."])
        #expect(fs.files == [encode])
        #expect(bytes(fs, encode) == 400)
        let entry = try #require(HistoryEntry(job: job, finishedAt: Date()))
        #expect(entry.outputPath == encode)
        #expect(entry.failureMessage == "Interrupted by quitting. " + asked.joined(separator: " "))
        #expect(entry.compression == nil)
    }

    /// Stay Open: the job ends failed, pointing at the download, history records it, and the
    /// queue runs the next download normally.
    @Test func stayOpenRecordsWhereTheDownloadIsAndTheQueueGoesOn() async {
        let fs = FakeFileSystem()
        fs.add("/tmp/out/vod.mp4", size: 5)
        fs.block("/tmp/out/vod.mp4")
        let runner = FakeCommandRunner(.events([.exited(0)]), .hangAfter([.stdout("progress=continue")]),
                                       .events([.exited(0)]))
        let queue = makeQueue(runner, fs: fs, collision: .overwrite)
        var recorded: [DownloadJob] = []
        queue.onJobFinished = { recorded.append($0) }
        let job = queue.enqueue(vod(), title: "VOD")
        #expect(await eventually { job.isCompressing && runner.requests.count == 2 })
        let (staging, encode) = (staging(job), encode(job))

        #expect(!queue.stopForQuit { _ in .stayOpen })
        let message = "Interrupted by quitting. Couldn't move the download into place (the file is locked). "
            + "It's at \(staging). Kept the partial compressed file at \(encode)."
        #expect(job.status == .failed(message))
        #expect(path(job.outputURL) == staging)
        #expect(job.exitCode == 0, "the download itself had finished")
        #expect(recorded.map(\.id) == [job.id], "history is recorded while the app is open")

        await queue.waitUntilIdle()
        #expect(job.status == .failed(message), "the job's own post-run handling doesn't overwrite it")
        #expect(recorded.map(\.id) == [job.id], "the returning task doesn't record history twice")
        #expect(Set(fs.files) == ["/tmp/out/vod.mp4", staging, encode])

        let next = queue.enqueue(.video(VideoDownloadOptions(videoID: "436785577",
                                                             outputURL: URL(fileURLWithPath: "/tmp/out/next.mp4"))),
                                 title: "Next")
        await queue.waitUntilIdle()
        #expect(next.status == .done, "the queue runs again")
        #expect(fs.files.contains("/tmp/out/next.mp4"))
        #expect(recorded.map(\.id) == [job.id, next.id])
    }

    /// Quit Anyway leaves the files as they are, and `applicationWillTerminate` repeats nothing.
    @Test func quitAnywayLeavesTheFilesAndRecordsWhereTheyAre() async {
        let fs = FakeFileSystem()
        fs.add("/tmp/out/vod.mp4", size: 5)
        fs.block("/tmp/out/vod.mp4")
        let runner = FakeCommandRunner(.events([.exited(0)]), .hangAfter([.stdout("progress=continue")]))
        let queue = makeQueue(runner, fs: fs, collision: .overwrite)
        var recorded: [DownloadJob] = []
        queue.onJobFinished = { recorded.append($0) }
        let job = queue.enqueue(vod(), title: "VOD")
        #expect(await eventually { job.isCompressing && runner.requests.count == 2 })
        let (staging, encode) = (staging(job), encode(job))

        var asks = 0
        #expect(queue.stopForQuit { _ in asks += 1; return .quitAnyway })
        #expect(asks == 1)
        #expect(recorded.map(\.id) == [job.id])
        if case .failed = job.status {} else { Issue.record("expected a failure, got \(job.status)") }

        fs.unblock("/tmp/out/vod.mp4")
        #expect(queue.cancelAllForTermination().isEmpty)
        #expect(runner.terminateAllCalls == 1, "processes were stopped once")
        #expect(Set(fs.files) == ["/tmp/out/vod.mp4", staging, encode], "files are left where they are")
        await queue.waitUntilIdle()
        #expect(recorded.map(\.id) == [job.id])
    }

    /// Jobs queued behind the compressing one are cancelled, and the task that resumes after
    /// ffmpeg is stopped neither redoes the file work nor starts them.
    @Test func quittingNeverStartsTheNextJob() async {
        let fs = FakeFileSystem()
        let runner = FakeCommandRunner(.events([.exited(0)]), .hangAfter([.stdout("progress=continue")]))
        let queue = makeQueue(runner, fs: fs)
        let job = queue.enqueue(vod(), title: "VOD")
        let queued = queue.enqueue(vod(nil), title: "Queued")
        #expect(await eventually { job.isCompressing && runner.requests.count == 2 })

        #expect(queue.stopForQuit { _ in
            Issue.record("nothing to ask about")
            return .quitAnyway
        })
        await queue.waitUntilIdle()
        #expect(runner.requests.count == 2)
        #expect(queued.status == .cancelled)
        #expect(job.status == .cancelled)
        #expect(fs.files == ["/tmp/out/vod.mp4"])
        #expect(fs.moved.count == 1)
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
