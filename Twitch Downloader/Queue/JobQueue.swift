import Foundation
import Observation

/// What a job needs from the outside world at the moment it starts.
nonisolated struct JobContext: Sendable {
    var cliURL: URL
    var ffmpegURL: URL?
    var collision: CollisionPolicy
    var workingDirectory: URL?
    /// Parent folder for per-job VOD segment caches (`--temp-path`). nil leaves the CLI's default.
    var jobTempRoot: URL?
    /// `--threads` for VOD and chat downloads. nil leaves the CLI's default (4).
    var downloadThreads: Int?
}

nonisolated struct JobSetupError: LocalizedError {
    var message: String
    var errorDescription: String? { message }
}

/// In-memory queue that runs one CLI job at a time.
@Observable
final class JobQueue {
    private(set) var jobs: [DownloadJob] = []
    private(set) var currentJob: DownloadJob?
    /// Called once for every job that actually ran, after its final status is set
    /// (done, failed or cancelled while running). Jobs cancelled while still queued, and
    /// jobs interrupted by quitting the app, never reach it. Used for download history.
    @ObservationIgnored var onJobFinished: ((DownloadJob) -> Void)?

    @ObservationIgnored private var currentTask: Task<Void, Never>?
    /// The running job's CLI run, once launched; what `cancel` asks the runner to terminate.
    @ObservationIgnored private var currentRequestID: UUID?
    /// What the running job would clean up after a cancel; used when the app quits, because
    /// the async cleanup after the cancel never gets to run then.
    @ObservationIgnored private var activeCleanup: (job: DownloadJob, outputExisted: Bool, temp: URL?)?
    @ObservationIgnored private let runner: any CommandRunner
    @ObservationIgnored private let makeContext: (JobOptions) throws -> JobContext
    @ObservationIgnored private let fileExists: (URL) -> Bool
    @ObservationIgnored private let prepareDirectory: (URL) throws -> Void
    @ObservationIgnored private let removeItem: (URL) throws -> Void

    /// - Parameters:
    ///   - makeContext: resolves binaries and settings when a job starts (so Settings
    ///     changes apply to queued jobs). Throw `JobSetupError` to fail the job.
    init(
        runner: any CommandRunner,
        makeContext: @escaping (JobOptions) throws -> JobContext,
        fileExists: @escaping (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) },
        prepareDirectory: @escaping (URL) throws -> Void = {
            try FileManager.default.createDirectory(at: $0, withIntermediateDirectories: true)
        },
        removeItem: @escaping (URL) throws -> Void = { try FileManager.default.removeItem(at: $0) }
    ) {
        self.runner = runner
        self.makeContext = makeContext
        self.fileExists = fileExists
        self.prepareDirectory = prepareDirectory
        self.removeItem = removeItem
    }

    var isBusy: Bool { currentJob != nil }
    var hasFinishedJobs: Bool { jobs.contains { $0.status.isFinished } }

    @discardableResult
    func enqueue(_ options: JobOptions, title: String) -> DownloadJob {
        let job = DownloadJob(title: title, options: options)
        jobs.append(job)
        startNextIfIdle()
        return job
    }

    /// A queued job is cancelled at once. A running one is asked to stop: the runner sends
    /// SIGTERM (SIGKILL after a grace period) and the job keeps consuming output until the
    /// process has really exited. Only then does it clean up and let the next job start, so a
    /// dying CLI never overlaps the next one or writes into files already deleted.
    func cancel(_ job: DownloadJob) {
        switch job.status {
        case .queued:
            job.markCancelled()
        case .running where job === currentJob && !job.cancelRequested:
            job.cancelRequested = true
            job.markStopping()
            // Not launched yet: `execute` checks `cancelRequested` before it starts anything.
            if let currentRequestID { runner.terminate(currentRequestID) }
        default:
            break
        }
    }

    func cancelCurrent() {
        if let currentJob { cancel(currentJob) }
    }

    /// Cancels every queued job and the running one.
    func cancelAll() {
        for job in jobs where job.status == .queued { job.markCancelled() }
        cancelCurrent()
    }

    /// For app termination: cancels everything, stops every process the runner started and
    /// waits (at most `timeout`) for them to exit, then deletes the running job's segment
    /// cache and partial output, since the asynchronous cleanup never runs while the app exits.
    ///
    /// The runner is shared with `InfoFetcher`, so this also stops a running Get Info.
    func cancelAllForTermination(timeout: TimeInterval = 3) {
        let cleanup = activeCleanup
        for job in jobs where job.status == .queued { job.markCancelled() }
        currentJob?.cancelRequested = true
        // Not task cancellation: that only signals the CLI right away if the task happens to be
        // suspended inside the stream's `next()`, and quitting can't wait for it to get there.
        runner.terminateAll(timeout: timeout)
        guard let cleanup else { return }
        if let temp = cleanup.temp { try? removeItem(temp) }
        if !cleanup.outputExisted, fileExists(cleanup.job.outputURL) { try? removeItem(cleanup.job.outputURL) }
    }

    func remove(_ job: DownloadJob) {
        guard job.status.isFinished else { return }
        jobs.removeAll { $0 === job }
    }

    func clearFinished() {
        jobs.removeAll { $0.status.isFinished }
    }

    /// Suspends until no job is running or queued. Used by tests.
    func waitUntilIdle() async {
        while let task = currentTask {
            await task.value
        }
    }

    // MARK: Running

    private func startNextIfIdle() {
        guard currentJob == nil, let next = jobs.first(where: { $0.status == .queued }) else { return }
        currentJob = next
        next.markRunning()
        currentTask = Task {
            await self.execute(next)
            self.onJobFinished?(next)
            self.currentJob = nil
            self.currentTask = nil
            self.startNextIfIdle()
        }
    }

    private func execute(_ job: DownloadJob) async {
        // Cancelled between being marked running and this task starting: launch nothing.
        guard !job.cancelRequested else {
            job.markCancelled()
            return
        }
        let context: JobContext
        do {
            context = try makeContext(job.options)
        } catch {
            job.markFailed(error.localizedDescription)
            return
        }

        let output = OutputPathResolver.resolve(job.options.outputURL, policy: context.collision, fileExists: fileExists)
        job.outputURL = output
        do {
            try prepareDirectory(output.deletingLastPathComponent())
        } catch {
            job.markFailed("Couldn't create the output folder: \(error.localizedDescription)")
            return
        }

        // Remember whether the output already existed, so a cancel only ever deletes a
        // partial file this job created.
        let outputExisted = fileExists(output)

        // VOD segments can be gigabytes; give the CLI a per-job cache we always delete,
        // because a cancelled (killed) CLI never cleans up its own.
        var jobTemp: URL?
        if case .video = job.options, let root = context.jobTempRoot {
            let dir = root.appending(path: job.id.uuidString, directoryHint: .isDirectory)
            if (try? prepareDirectory(dir)) != nil { jobTemp = dir }
        }
        activeCleanup = (job, outputExisted, jobTemp)
        defer {
            activeCleanup = nil
            if let jobTemp { try? removeItem(jobTemp) }
        }

        let request = CommandRequest(
            executableURL: context.cliURL,
            arguments: CLIArgumentBuilder.arguments(
                for: job.options.withOutputURL(output),
                ffmpegURL: job.options.needsFFmpeg ? context.ffmpegURL : nil,
                collision: context.collision,
                tempDirectory: jobTemp,
                threads: context.downloadThreads
            ),
            workingDirectory: context.workingDirectory
        )
        job.recordCommand(request)

        currentRequestID = request.id
        defer { currentRequestID = nil }
        var exitCode: Int32?
        do {
            for try await event in runner.run(request) {
                switch event {
                case .stdout(let line): job.handle(line, isStderr: false)
                case .stderr(let line): job.handle(line, isStderr: true)
                case .exited(let code): exitCode = code
                }
            }
        } catch {
            if !job.cancelRequested {
                job.markFailed(error.localizedDescription)
                return
            }
        }

        if exitCode == 0 {
            // Finished on its own: the CLI exits 143 on SIGTERM, so 0 means the download was
            // complete even if a cancel arrived while its last output was still draining.
            job.finish(exitCode: 0)
        } else if job.cancelRequested || Task.isCancelled {
            if !outputExisted, fileExists(job.outputURL), (try? removeItem(job.outputURL)) != nil {
                job.note("Removed the partial file \(job.outputURL.path(percentEncoded: false)).")
            }
            job.markCancelled()
        } else {
            job.finish(exitCode: exitCode)
        }
    }
}
