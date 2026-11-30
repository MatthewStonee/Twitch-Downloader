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
        await queue.waitUntilIdle()

        #expect(job.status == .cancelled)
        #expect(runner.cancellations == 1)
        #expect(queue.currentJob == nil)
    }

    @Test func cancelQueuedJobNeverRuns() async {
        let runner = FakeCommandRunner(.hangAfter([]), .events([.exited(0)]))
        let queue = makeQueue(runner)
        let first = queue.enqueue(clip("a.mp4"), title: "a")
        let second = queue.enqueue(clip("b.mp4"), title: "b")
        #expect(second.status == .queued)

        queue.cancel(second)
        #expect(second.status == .cancelled)
        queue.cancel(first)
        await queue.waitUntilIdle()

        #expect(first.status == .cancelled)
        #expect(runner.requests.count == 1)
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
}
