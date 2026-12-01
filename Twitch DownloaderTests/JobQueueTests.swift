import Foundation
import Testing
@testable import Twitch_Downloader

@MainActor
@Suite("JobQueue")
struct JobQueueTests {
    let cli = URL(fileURLWithPath: "/fake/TwitchDownloaderCLI")
    let ffmpeg = URL(fileURLWithPath: "/fake/ffmpeg")

    func makeQueue(_ runner: FakeCommandRunner, collision: CollisionPolicy = .rename,
                   existing: Set<String> = []) -> JobQueue {
        JobQueue(
            runner: runner,
            makeContext: { [cli, ffmpeg] _ in JobContext(cliURL: cli, ffmpegURL: ffmpeg, collision: collision) },
            fileExists: { existing.contains($0.path(percentEncoded: false)) },
            prepareDirectory: { _ in }
        )
    }

    func clip(_ name: String = "clip.mp4") -> JobOptions {
        .clip(ClipDownloadOptions(clipSlug: "BashfulHelpfulSalamanderPrimeMe",
                                  outputURL: URL(fileURLWithPath: "/tmp/out/\(name)")))
    }

    // MARK: Success

    @Test func successfulClipDownload() async throws {
        let runner = FakeCommandRunner(.events(try Fixture.events("clipdownload")))
        let queue = makeQueue(runner)

        let job = queue.enqueue(clip(), title: "Breathtaking")
        #expect(job.status == .running) // starts immediately
        await queue.waitUntilIdle()

        #expect(job.status == .done)
        #expect(job.progress == 1)
        #expect(job.exitCode == 0)
        #expect(queue.currentJob == nil)

        let request = try #require(runner.requests.first)
        #expect(request.executableURL == cli)
        #expect(request.arguments.contains(["--ffmpeg-path", "/fake/ffmpeg"]))

        // `\r` redraws collapse: one log line per phase, not one per percent.
        let texts = job.log.map(\.text)
        #expect(texts.first?.hasPrefix("$ /fake/TwitchDownloaderCLI clipdownload") == true)
        #expect(texts.filter { $0.contains("Downloading Clip") } == ["[STATUS] - Downloading Clip 100%"])
        #expect(texts.last == "[STATUS] - Encoding Clip Metadata 100%")
    }

    @Test func downloadThreadsReachVODsButNotClips() async throws {
        let runner = FakeCommandRunner(.events([.exited(0)]), .events([.exited(0)]))
        let queue = JobQueue(
            runner: runner,
            makeContext: { [cli, ffmpeg] _ in
                JobContext(cliURL: cli, ffmpegURL: ffmpeg, collision: .rename, downloadThreads: 8)
            },
            fileExists: { _ in false },
            prepareDirectory: { _ in }
        )
        let vod = queue.enqueue(.video(VideoDownloadOptions(videoID: "1", outputURL: URL(fileURLWithPath: "/tmp/v.mp4"))),
                                title: "VOD")
        let clipJob = queue.enqueue(clip(), title: "Clip")
        await queue.waitUntilIdle()

        #expect(vod.commandLine?.contains("--threads 8") == true, "\(vod.commandLine ?? "")")
        #expect(clipJob.commandLine?.contains("--threads") == false, "\(clipJob.commandLine ?? "")")
    }

    @Test func progressAndStatusUpdateWhileRunning() async throws {
        let runner = FakeCommandRunner(.hangAfter([
            .stdout("[STATUS] - Fetching Video Info [1/4]"),
            .stdout("[STATUS] - Downloading 45% [2/4]"),
        ]))
        let queue = makeQueue(runner)
        let job = queue.enqueue(.video(VideoDownloadOptions(videoID: "1", outputURL: URL(fileURLWithPath: "/tmp/v.mp4"))),
                                title: "VOD")
        #expect(await eventually { job.progress == 0.45 })
        #expect(job.statusText == "Downloading 45% [2/4]")
        queue.cancel(job)
        await queue.waitUntilIdle()
    }

    @Test func chatDownloadGetsNoFFmpegPath() async throws {
        let runner = FakeCommandRunner(.events(try Fixture.events("chatdownload")))
        let queue = makeQueue(runner)
        let job = queue.enqueue(.chatDownload(ChatDownloadOptions(id: "436785577", outputURL: URL(fileURLWithPath: "/tmp/c.json"))),
                                title: "Chat")
        await queue.waitUntilIdle()
        #expect(job.status == .done)
        #expect(runner.requests.first?.arguments.contains("--ffmpeg-path") == false)
    }

    // MARK: Failure

    @Test func handledErrorUsesTheErrorLine() async throws {
        let runner = FakeCommandRunner(.events(try Fixture.events("clipdownload-badid")))
        let queue = makeQueue(runner)
        let job = queue.enqueue(clip(), title: "Bad")
        await queue.waitUntilIdle()
        #expect(job.status == .failed("Unable to parse Clip ID/URL."))
        #expect(job.exitCode == 1)
        #expect(job.log.contains { $0.isError && $0.text == "[ERROR] - Unable to parse Clip ID/URL." })
    }

    @Test func missingFFmpegFailure() async throws {
        let runner = FakeCommandRunner(.events(try Fixture.events("clipdownload-noffmpeg")))
        let queue = makeQueue(runner)
        let job = queue.enqueue(clip(), title: "No ffmpeg")
        await queue.waitUntilIdle()
        guard case .failed(let message) = job.status else { Issue.record("expected failure"); return }
        #expect(message.hasPrefix("Unable to find FFmpeg"))
    }

    @Test func crashFailureMentionsTheException() async throws {
        let runner = FakeCommandRunner(.events(try Fixture.events("clipdownload-dead")))
        let queue = makeQueue(runner)
        let job = queue.enqueue(clip(), title: "Dead")
        await queue.waitUntilIdle()
        guard case .failed(let message) = job.status else { Issue.record("expected failure"); return }
        #expect(job.exitCode == 134)
        #expect(message.contains("crashed"))
        #expect(message.contains("System.AggregateException"))
        #expect(job.log.contains { $0.isError && $0.text.hasPrefix("at TwitchDownloaderCore") })
    }

    @Test func unknownNonZeroExit() async {
        let runner = FakeCommandRunner(.events([.exited(7)]))
        let queue = makeQueue(runner)
        let job = queue.enqueue(clip(), title: "x")
        await queue.waitUntilIdle()
        #expect(job.status == .failed("TwitchDownloaderCLI exited with code 7."))
    }

    @Test func launchFailure() async {
        let runner = FakeCommandRunner(.failure(.launchFailed("permission denied")))
        let queue = makeQueue(runner)
        let job = queue.enqueue(clip(), title: "x")
        await queue.waitUntilIdle()
        #expect(job.status == .failed("Couldn't start TwitchDownloaderCLI: permission denied"))
    }

    @Test func missingBinaryFailsBeforeLaunching() async {
        let runner = FakeCommandRunner()
        let queue = JobQueue(runner: runner,
                             makeContext: { _ in throw JobSetupError(message: "TwitchDownloaderCLI not found.") },
                             prepareDirectory: { _ in })
        let job = queue.enqueue(clip(), title: "x")
        await queue.waitUntilIdle()
        #expect(job.status == .failed("TwitchDownloaderCLI not found."))
        #expect(runner.requests.isEmpty)
    }

    // MARK: Cancel

    @Test func cancelRunningJob() async {
        let runner = FakeCommandRunner(.hangAfter([.stdout("[STATUS] - Downloading Clip 10%")]))
        let queue = makeQueue(runner)
        let job = queue.enqueue(clip(), title: "x")
        #expect(await eventually { job.progress == 0.1 })

        queue.cancelCurrent()
        #expect(job.statusText == "Cancelling…")
        await queue.waitUntilIdle()

        #expect(job.status == .cancelled)
        #expect(runner.terminations == [runner.requests[0].id])
        #expect(runner.cancellations == 0, "cancel terminates the process; it doesn't abandon the stream")
        #expect(queue.currentJob == nil)
    }

    /// A8: the next job used to start while the cancelled CLI was still alive.
    @Test func nextJobWaitsForTheCancelledProcessToExit() async {
        let runner = FakeCommandRunner(.runUntilExit([.stdout("[STATUS] - Downloading 1% [2/4]")]), .events([.exited(0)]))
        let queue = makeQueue(runner)
        let first = queue.enqueue(clip("a.mp4"), title: "a")
        let second = queue.enqueue(clip("b.mp4"), title: "b")
        #expect(await eventually { first.progress == 0.01 })

        queue.cancel(first)
        try? await Task.sleep(for: .milliseconds(100))
        #expect(first.status == .running, "still exiting")
        #expect(second.status == .queued)
        #expect(runner.requests.count == 1)

        runner.exit(143)
        await queue.waitUntilIdle()
        #expect(first.status == .cancelled)
        #expect(second.status == .done)
    }

    /// A6: a CLI that already exited 0 finished the download, even if a cancel arrived while
    /// its last output drained. (The real CLI exits 143 on SIGTERM.)
    @Test func cancelAfterTheCLIFinishedKeepsTheJobDone() async {
        let runner = FakeCommandRunner(.runUntilExit([.stdout("[STATUS] - Downloading Clip 100%")]))
        let queue = makeQueue(runner)
        let job = queue.enqueue(clip(), title: "x")
        #expect(await eventually { job.progress == 1 })

        queue.cancel(job)
        runner.exit(0)
        await queue.waitUntilIdle()
        #expect(job.status == .done)
    }

    /// A16: cancelled before its task ran: no CLI launch, and Cancelled rather than Failed.
    @Test func cancelBeforeSetupLaunchesNothing() async {
        let runner = FakeCommandRunner()
        let queue = JobQueue(runner: runner, makeContext: { _ in throw JobSetupError(message: "CLI missing") },
                             fileExists: { _ in false }, prepareDirectory: { _ in })
        var finished: [DownloadJob.Status] = []
        queue.onJobFinished = { finished.append($0.status) }
        let job = queue.enqueue(clip(), title: "x")
        queue.cancelCurrent() // same main-actor turn: the job's task hasn't started yet
        await queue.waitUntilIdle()

        #expect(job.status == .cancelled)
        #expect(runner.requests.isEmpty)
        #expect(finished == [.cancelled])
    }

    @Test func cancelQueuedJobNeverRuns() async {
        let runner = FakeCommandRunner(.hangAfter([]), .events([.exited(0)]))
        let queue = makeQueue(runner)
        let first = queue.enqueue(clip("a.mp4"), title: "a")
        let second = queue.enqueue(clip("b.mp4"), title: "b")
        #expect(second.status == .queued)

        queue.cancel(second)
        #expect(second.status == .cancelled)
        #expect(await eventually { runner.requests.count == 1 }) // first has launched
        queue.cancel(first)
        await queue.waitUntilIdle()

        #expect(first.status == .cancelled)
        #expect(runner.requests.count == 1)
    }

    @Test func cancelAllStopsRunningAndQueuedJobs() async {
        let runner = FakeCommandRunner(.hangAfter([.stdout("[STATUS] - Downloading 1% [2/4]")]))
        let queue = makeQueue(runner)
        let running = queue.enqueue(clip("a.mp4"), title: "a")
        let waiting = queue.enqueue(clip("b.mp4"), title: "b")
        #expect(await eventually { running.progress == 0.01 })

        queue.cancelAll()
        #expect(runner.terminations.count == 1)
        await queue.waitUntilIdle()

        #expect(running.status == .cancelled)
        #expect(waiting.status == .cancelled)
        #expect(runner.requests.count == 1)
    }

    @Test func jobRemembersItsCommandLine() async {
        let queue = makeQueue(FakeCommandRunner(.events([.exited(0)])))
        let job = queue.enqueue(clip(), title: "x")
        await queue.waitUntilIdle()
        #expect(job.commandLine?.hasPrefix("/fake/TwitchDownloaderCLI clipdownload --id BashfulHelpfulSalamanderPrimeMe") == true)
    }

    @Test func onJobFinishedFiresOnceForEveryJobThatRan() async {
        let runner = FakeCommandRunner(.events([.exited(0)]), .events([.exited(1)]), .hangAfter([]))
        let queue = makeQueue(runner)
        var finished: [String] = []
        queue.onJobFinished = { finished.append("\($0.title):\($0.status)") }

        queue.enqueue(clip("a.mp4"), title: "done")
        queue.enqueue(clip("b.mp4"), title: "failed")
        let running = queue.enqueue(clip("c.mp4"), title: "cancelled")
        let queued = queue.enqueue(clip("d.mp4"), title: "neverRan")
        queue.cancel(queued)
        #expect(await eventually { running.status == .running })
        queue.cancel(running)
        await queue.waitUntilIdle()

        #expect(finished == [
            "done:done",
            "failed:failed(\"TwitchDownloaderCLI exited with code 1.\")",
            "cancelled:cancelled",
        ])
    }

    @Test func cancellingAFinishedJobDoesNothing() async {
        let queue = makeQueue(FakeCommandRunner(.events([.exited(0)])))
        let job = queue.enqueue(clip(), title: "x")
        await queue.waitUntilIdle()
        queue.cancel(job)
        #expect(job.status == .done)
    }

    // MARK: Ordering + housekeeping

    @Test func runsJobsOneAtATimeInOrder() async {
        let runner = FakeCommandRunner(.events([.exited(0)]), .events([.exited(1)]), .events([.exited(0)]))
        let queue = makeQueue(runner)
        let jobs = ["a", "b", "c"].map { queue.enqueue(clip("\($0).mp4"), title: $0) }
        #expect(jobs.map(\.status) == [.running, .queued, .queued])

        await queue.waitUntilIdle()

        #expect(jobs[0].status == .done)
        #expect(jobs[1].status == .failed("TwitchDownloaderCLI exited with code 1."))
        #expect(jobs[2].status == .done)
        #expect(runner.requests.map { $0.arguments[4] } == ["/tmp/out/a.mp4", "/tmp/out/b.mp4", "/tmp/out/c.mp4"])
    }

    @Test func clearFinishedKeepsQueuedAndRunning() async {
        let runner = FakeCommandRunner(.events([.exited(0)]), .hangAfter([]))
        let queue = makeQueue(runner)
        let done = queue.enqueue(clip("a.mp4"), title: "a")
        await queue.waitUntilIdle()
        let running = queue.enqueue(clip("b.mp4"), title: "b")
        let waiting = queue.enqueue(clip("c.mp4"), title: "c")
        #expect(done.status == .done)

        queue.clearFinished()
        #expect(queue.jobs.map(\.title) == ["b", "c"])

        queue.cancel(waiting)
        queue.cancel(running)
        await queue.waitUntilIdle()
        queue.clearFinished()
        #expect(queue.jobs.isEmpty)
    }

    // MARK: Output path

    @Test func renamePolicyPicksAFreeName() async throws {
        let runner = FakeCommandRunner(.events([.exited(0)]))
        let queue = makeQueue(runner, collision: .rename, existing: ["/tmp/out/clip.mp4"])
        let job = queue.enqueue(clip(), title: "x")
        await queue.waitUntilIdle()
        #expect(job.outputURL.path(percentEncoded: false) == "/tmp/out/clip (1).mp4")
        let args = try #require(runner.requests.first?.arguments)
        #expect(args.contains(["--output", "/tmp/out/clip (1).mp4"]))
        #expect(args.contains(["--collision", "Rename"]))
    }

    @Test func overwritePolicyKeepsTheName() async throws {
        let runner = FakeCommandRunner(.events([.exited(0)]))
        let queue = makeQueue(runner, collision: .overwrite, existing: ["/tmp/out/clip.mp4"])
        let job = queue.enqueue(clip(), title: "x")
        await queue.waitUntilIdle()
        #expect(job.outputURL.path(percentEncoded: false) == "/tmp/out/clip.mp4")
        #expect(try #require(runner.requests.first).arguments.contains(["--collision", "Overwrite"]))
    }

    @Test func cliReportedRenameUpdatesOutput() async throws {
        let runner = FakeCommandRunner(.events(try Fixture.events("clipdownload-rename")))
        let queue = makeQueue(runner)
        let job = queue.enqueue(clip(), title: "x")
        await queue.waitUntilIdle()
        #expect(job.outputURL.path(percentEncoded: false) == "/tmp/td-fixtures/clip (1).mp4")
    }

    // MARK: Cleanup

    func makeQueue(_ runner: FakeCommandRunner, fs: FakeFileSystem, collision: CollisionPolicy = .rename,
                   tempRoot: URL? = URL(fileURLWithPath: "/tmp/jobs")) -> JobQueue {
        JobQueue(
            runner: runner,
            makeContext: { [cli, ffmpeg] _ in
                JobContext(cliURL: cli, ffmpegURL: ffmpeg, collision: collision, jobTempRoot: tempRoot)
            },
            fileExists: fs.exists,
            prepareDirectory: fs.createDirectory,
            removeItem: fs.remove
        )
    }

    func vod(_ name: String = "vod.mp4") -> JobOptions {
        .video(VideoDownloadOptions(videoID: "436785577", outputURL: URL(fileURLWithPath: "/tmp/out/\(name)")))
    }

    @Test func videoJobsGetAPerJobTempFolderThatIsDeletedAfterwards() async throws {
        let fs = FakeFileSystem()
        let runner = FakeCommandRunner(.events(try Fixture.events("videodownload")))
        let queue = makeQueue(runner, fs: fs)
        let job = queue.enqueue(vod(), title: "VOD")
        await queue.waitUntilIdle()

        #expect(job.status == .done)
        let tempDir = "/tmp/jobs/\(job.id.uuidString)/"
        let args = try #require(runner.requests.first?.arguments)
        let tempArg = try #require(args.firstIndex(of: "--temp-path")).advanced(by: 1)
        #expect(args[tempArg].hasPrefix("/tmp/jobs/\(job.id.uuidString)"))
        #expect(fs.created.contains { $0.hasPrefix("/tmp/jobs/\(job.id.uuidString)") })
        #expect(fs.removed.contains { $0.hasPrefix(String(tempDir.dropLast())) })
        #expect(!fs.removed.contains("/tmp/out/vod.mp4"), "a finished download is never deleted")
    }

    @Test func otherJobsKeepTheCLIsSharedCache() async throws {
        let runner = FakeCommandRunner(.events([.exited(0)]), .events([.exited(0)]))
        let queue = makeQueue(runner, fs: FakeFileSystem())
        queue.enqueue(clip(), title: "clip")
        queue.enqueue(.chatDownload(ChatDownloadOptions(id: "1", outputURL: URL(fileURLWithPath: "/tmp/c.json"))), title: "chat")
        await queue.waitUntilIdle()
        #expect(runner.requests.allSatisfy { !$0.arguments.contains("--temp-path") })
    }

    @Test func cancelDeletesThePartialFileItCreated() async {
        let fs = FakeFileSystem()
        let runner = FakeCommandRunner(.hangAfter([.stdout("[STATUS] - Finalizing Video 0% [4/4]")]))
        let queue = makeQueue(runner, fs: fs)
        let job = queue.enqueue(vod(), title: "VOD")
        #expect(await eventually { job.statusText.hasPrefix("Finalizing") })
        fs.add("/tmp/out/vod.mp4") // ffmpeg started writing the output

        queue.cancel(job)
        await queue.waitUntilIdle()

        #expect(job.status == .cancelled)
        #expect(fs.removed.contains("/tmp/out/vod.mp4"))
        #expect(job.log.contains { $0.text.hasPrefix("Removed the partial file /tmp/out/vod.mp4") })
        #expect(fs.removed.contains { $0.hasPrefix("/tmp/jobs/") }, "segment cache is removed on cancel too")
    }

    @Test func cancelNeverDeletesAFileThatExistedBefore() async {
        let fs = FakeFileSystem(files: ["/tmp/out/vod.mp4"])
        let runner = FakeCommandRunner(.hangAfter([.stdout("[STATUS] - Downloading 5% [2/4]")]))
        let queue = makeQueue(runner, fs: fs, collision: .overwrite)
        let job = queue.enqueue(vod(), title: "VOD")
        #expect(await eventually { job.progress == 0.05 })

        queue.cancel(job)
        await queue.waitUntilIdle()

        #expect(job.status == .cancelled)
        #expect(!fs.removed.contains("/tmp/out/vod.mp4"))
    }

    @Test func terminationCleansUpSynchronously() async {
        let fs = FakeFileSystem()
        let runner = FakeCommandRunner(.hangAfter([.stdout("[STATUS] - Downloading 3% [2/4]")]))
        let queue = makeQueue(runner, fs: fs)
        let job = queue.enqueue(vod(), title: "VOD")
        #expect(await eventually { job.progress == 0.03 })
        fs.add("/tmp/out/vod.mp4")

        queue.cancelAllForTermination()
        // No awaiting: the app is about to exit, so the processes must already be stopped
        // and the cleanup done.
        #expect(runner.terminateAllCalls == 1)
        #expect(fs.removed.contains("/tmp/out/vod.mp4"))
        #expect(fs.removed.contains { $0.hasPrefix("/tmp/jobs/\(job.id.uuidString)") })
        await queue.waitUntilIdle()
    }

    @Test func failedJobsKeepTheirOutput() async throws {
        let fs = FakeFileSystem()
        let runner = FakeCommandRunner(.events([.exited(1)]))
        let queue = makeQueue(runner, fs: fs)
        let job = queue.enqueue(vod(), title: "VOD")
        fs.add("/tmp/out/vod.mp4")
        await queue.waitUntilIdle()
        guard case .failed = job.status else { Issue.record("expected failure"); return }
        #expect(!fs.removed.contains("/tmp/out/vod.mp4"))
    }
}
