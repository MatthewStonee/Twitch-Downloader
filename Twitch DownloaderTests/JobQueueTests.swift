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
        makeQueue(runner, fs: FakeFileSystem(files: existing), collision: collision, tempRoot: nil)
    }

    /// Like the real CLI: the file it was told to write (`--output`) exists once it has run.
    func cliWritesOutput(_ runner: FakeCommandRunner, into fs: FakeFileSystem) {
        runner.onRun = { request in
            if let flag = request.arguments.firstIndex(of: "--output") { fs.add(request.arguments[flag + 1]) }
        }
    }

    nonisolated func outputArgument(_ request: CommandRequest?) -> String? {
        guard let request, let flag = request.arguments.firstIndex(of: "--output") else { return nil }
        return request.arguments[flag + 1]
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
            files: FakeFileSystem().jobFiles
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
                             files: FakeFileSystem().jobFiles)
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
                             files: FakeFileSystem().jobFiles)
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
        #expect(runner.requests.map { outputArgument($0)?.hasPrefix("/tmp/out/") == true } == [true, true, true])
        #expect(runner.requests.map { URL(fileURLWithPath: outputArgument($0) ?? "").lastPathComponent.prefix(10) }
                == ["a.partial-", "b.partial-", "c.partial-"])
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

    @Test func renamePolicyPicksAFreeNameWhenTheFileMovesIntoPlace() async throws {
        let fs = FakeFileSystem(files: ["/tmp/out/clip.mp4"])
        let runner = FakeCommandRunner(.events([.exited(0)]))
        let queue = makeQueue(runner, fs: fs, collision: .rename)
        let job = queue.enqueue(clip(), title: "x")
        await queue.waitUntilIdle()

        #expect(job.status == .done)
        #expect(job.outputURL.path(percentEncoded: false) == "/tmp/out/clip (1).mp4")
        let args = try #require(runner.requests.first?.arguments)
        #expect(args.contains(["--collision", "Overwrite"]), "the staging name is the job's own")
        #expect(fs.replaced.isEmpty && !fs.removed.contains("/tmp/out/clip.mp4"))
        // Copy Command shows the real name and the user's policy, not the staging file.
        #expect(job.commandLine?.contains("--output /tmp/out/clip.mp4") == true)
        #expect(job.commandLine?.contains("--collision Rename") == true)
    }

    @Test func overwritePolicyReplacesTheFileOnlyOnSuccess() async throws {
        let fs = FakeFileSystem(files: ["/tmp/out/clip.mp4"])
        let runner = FakeCommandRunner(.events([.exited(0)]))
        let queue = makeQueue(runner, fs: fs, collision: .overwrite)
        let job = queue.enqueue(clip(), title: "x")
        await queue.waitUntilIdle()

        #expect(job.outputURL.path(percentEncoded: false) == "/tmp/out/clip.mp4")
        #expect(fs.replaced == ["/tmp/out/clip.mp4"])
        #expect(fs.files == ["/tmp/out/clip.mp4"], "no staging file left behind")
    }

    @Test func cliReportedRenameIsTheFileThatMovesIntoPlace() async throws {
        let fs = FakeFileSystem(files: ["/tmp/td-fixtures/clip (1).mp4"])
        let runner = FakeCommandRunner(.events(try Fixture.events("clipdownload-rename")))
        let queue = makeQueue(runner, fs: fs)
        let job = queue.enqueue(clip(), title: "x")
        await queue.waitUntilIdle()
        #expect(job.outputURL.path(percentEncoded: false) == "/tmp/out/clip.mp4")
        #expect(fs.moved == ["/tmp/td-fixtures/clip (1).mp4 → /tmp/out/clip.mp4"])
    }

    /// A1: the CLI pastes `--output` into an FFmpeg argument string, where a `"` from a title
    /// split the path. It only ever sees the staging name now.
    @Test func doubleQuotesInTheNameNeverReachTheCLI() async throws {
        let fs = FakeFileSystem(files: ["/tmp/out/Match Final.mp4"])
        let runner = FakeCommandRunner(.events([.exited(0)]))
        let queue = makeQueue(runner, fs: fs)
        let job = queue.enqueue(clip(#"Match "Final".mp4"#), title: "x")
        await queue.waitUntilIdle()

        let output = try #require(outputArgument(runner.requests.first))
        #expect(!output.contains("\""))
        #expect(job.outputURL.path(percentEncoded: false) == #"/tmp/out/Match "Final".mp4"#)
        #expect(fs.files.contains("/tmp/out/Match Final.mp4"), "the look-alike file is untouched")
    }

    // MARK: Cleanup

    func makeQueue(_ runner: FakeCommandRunner, fs: FakeFileSystem, collision: CollisionPolicy = .rename,
                   tempRoot: URL? = URL(fileURLWithPath: "/tmp/jobs"), cliWrites: Bool = true) -> JobQueue {
        if cliWrites { cliWritesOutput(runner, into: fs) }
        return JobQueue(
            runner: runner,
            makeContext: { [cli, ffmpeg] _ in
                JobContext(cliURL: cli, ffmpegURL: ffmpeg, collision: collision, jobTempRoot: tempRoot)
            },
            files: fs.jobFiles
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

    func staging(of runner: FakeCommandRunner) -> String {
        outputArgument(runner.requests.first) ?? "<no request>"
    }

    @Test func cancelDeletesOnlyTheStagingFile() async {
        // A file already at the destination (Keep Both) must survive a cancel.
        let fs = FakeFileSystem(files: ["/tmp/out/vod.mp4"])
        let runner = FakeCommandRunner(.hangAfter([.stdout("[STATUS] - Finalizing Video 0% [4/4]")]))
        let queue = makeQueue(runner, fs: fs)
        let job = queue.enqueue(vod(), title: "VOD")
        #expect(await eventually { job.statusText.hasPrefix("Finalizing") })

        queue.cancel(job)
        await queue.waitUntilIdle()

        #expect(job.status == .cancelled)
        #expect(fs.removed.contains(staging(of: runner)))
        #expect(!fs.removed.contains("/tmp/out/vod.mp4"))
        #expect(job.log.contains { $0.text == "Removed the partial file." })
        #expect(fs.removed.contains { $0.hasPrefix("/tmp/jobs/") }, "segment cache is removed on cancel too")
        #expect(fs.files == ["/tmp/out/vod.mp4"])
    }

    /// A3: the CLI truncates its output file as soon as it starts, so under Replace the
    /// original used to be gone before anything was downloaded.
    @Test func cancelUnderReplaceKeepsTheOriginal() async {
        let fs = FakeFileSystem(files: ["/tmp/out/vod.mp4"])
        let runner = FakeCommandRunner(.hangAfter([.stdout("[STATUS] - Fetching Video Info [1/4]")]))
        let queue = makeQueue(runner, fs: fs, collision: .overwrite)
        let job = queue.enqueue(vod(), title: "VOD")
        #expect(await eventually { job.statusText.hasPrefix("Fetching") })
        #expect(staging(of: runner) != "/tmp/out/vod.mp4", "the CLI never opens the original")

        queue.cancel(job)
        await queue.waitUntilIdle()

        #expect(job.status == .cancelled)
        #expect(fs.replaced.isEmpty)
        #expect(fs.files == ["/tmp/out/vod.mp4"])
    }

    /// A2: a file that appears at the destination while the job runs isn't the job's to delete.
    @Test func aFileThatAppearsAtTheDestinationMidJobIsLeftAlone() async {
        let fs = FakeFileSystem()
        let runner = FakeCommandRunner(.hangAfter([.stdout("[STATUS] - Downloading 3% [2/4]")]), .runUntilExit([]))
        let queue = makeQueue(runner, fs: fs)
        let cancelled = queue.enqueue(vod(), title: "cancelled")
        #expect(await eventually { cancelled.progress == 0.03 })
        fs.add("/tmp/out/vod.mp4") // another app put a file there
        queue.cancel(cancelled)
        await queue.waitUntilIdle()
        #expect(fs.files == ["/tmp/out/vod.mp4"])

        // And a job that succeeds while it's there doesn't overwrite it under Keep Both.
        let finished = queue.enqueue(vod(), title: "finished")
        #expect(await eventually { runner.requests.count == 2 })
        runner.exit(0)
        await queue.waitUntilIdle()
        #expect(finished.outputURL.path(percentEncoded: false) == "/tmp/out/vod (1).mp4")
        #expect(fs.files == ["/tmp/out/vod (1).mp4", "/tmp/out/vod.mp4"])
    }

    @Test func terminationCleansUpSynchronously() async {
        let fs = FakeFileSystem(files: ["/tmp/out/vod.mp4"])
        let runner = FakeCommandRunner(.hangAfter([.stdout("[STATUS] - Downloading 3% [2/4]")]))
        let queue = makeQueue(runner, fs: fs)
        let job = queue.enqueue(vod(), title: "VOD")
        #expect(await eventually { job.progress == 0.03 })

        queue.cancelAllForTermination()
        // No awaiting: the app is about to exit, so the processes must already be stopped
        // and the cleanup done.
        #expect(runner.terminateAllCalls == 1)
        #expect(fs.removed.contains(staging(of: runner)))
        #expect(!fs.removed.contains("/tmp/out/vod.mp4"))
        let cache = "/tmp/jobs/\(job.id.uuidString)"
        #expect(fs.removed.contains { $0.hasPrefix(cache) })
        await queue.waitUntilIdle()
        #expect(fs.removed.filter { $0.hasPrefix(cache) }.count == 1)
    }

    /// A partial download that can't be deleted while quitting is reported with its path.
    @Test func terminationReportsAPartialItCannotDelete() async {
        let fs = FakeFileSystem()
        let runner = FakeCommandRunner(.hangAfter([.stdout("[STATUS] - Downloading 3% [2/4]")]))
        let queue = makeQueue(runner, fs: fs)
        let job = queue.enqueue(vod(), title: "VOD")
        #expect(await eventually { job.progress == 0.03 })
        let staging = staging(of: runner)
        fs.block(staging)

        #expect(queue.cancelAllForTermination() == ["Couldn't remove the partial download at \(staging) "
            + "(the file is locked)."])
        // Already stopped: a second quit (or `applicationWillTerminate`) neither asks nor retries.
        #expect(queue.stopForQuit { _ in
            Issue.record("nothing to ask about")
            return .stayOpen
        })
        #expect(fs.files == [staging])
        await queue.waitUntilIdle()
        #expect(job.status == .cancelled)
    }

    @Test func failedJobsKeepTheirPartialAsIncomplete() async throws {
        let fs = FakeFileSystem(files: ["/tmp/out/vod.mp4"])
        let runner = FakeCommandRunner(.events([.exited(1)]))
        let queue = makeQueue(runner, fs: fs, collision: .overwrite)
        let job = queue.enqueue(vod(), title: "VOD")
        await queue.waitUntilIdle()

        guard case .failed = job.status else { Issue.record("expected failure"); return }
        #expect(job.outputURL.path(percentEncoded: false) == "/tmp/out/vod (incomplete).mp4")
        #expect(fs.files == ["/tmp/out/vod (incomplete).mp4", "/tmp/out/vod.mp4"], "the original is untouched, even under Replace")
        #expect(job.log.contains { $0.text == "Kept the incomplete file as /tmp/out/vod (incomplete).mp4." })
    }

    @Test func failedJobsWithAnEmptyFileLeaveTheExistingDestinationAlone() async {
        let destination = "/tmp/out/vod.mp4"
        let fs = FakeFileSystem(files: [destination])
        let runner = FakeCommandRunner(.events([.exited(1)]))
        let queue = makeQueue(runner, fs: fs, cliWrites: false)
        runner.onRun = { request in fs.add(self.outputArgument(request) ?? "", size: 0) }
        let job = queue.enqueue(vod(), title: "VOD")
        await queue.waitUntilIdle()
        #expect(fs.files == [destination])
        #expect(job.outputURL.path(percentEncoded: false) == destination)
        #expect(queue.revealableOutput(for: job) == nil, "the older file belongs to another download")
    }

    /// A9: chat render exits 0 even when FFmpeg failed, so success needs a non-empty file.
    @Test func successWithoutAFileIsAFailure() async throws {
        for size in [nil, 0] as [Int?] {
            let fs = FakeFileSystem()
            let runner = FakeCommandRunner(.events([.stdout("[STATUS] - Rendering Video 100%"), .exited(0)]))
            let queue = makeQueue(runner, fs: fs, cliWrites: false)
            if let size { runner.onRun = { request in fs.add(self.outputArgument(request) ?? "", size: size) } }
            let job = queue.enqueue(.chatRender(ChatRenderOptions(inputURL: URL(fileURLWithPath: "/tmp/c.json"),
                                                                 outputURL: URL(fileURLWithPath: "/tmp/out/r.mp4"))),
                                    title: "Render")
            await queue.waitUntilIdle()
            #expect(job.status == .failed("TwitchDownloaderCLI reported success but didn't write r.mp4."))
            #expect(job.exitCode == 0, "the CLI's real exit code is kept")
            #expect(fs.files.isEmpty)
        }
    }
}
