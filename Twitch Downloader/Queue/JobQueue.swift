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
    @ObservationIgnored private var activeCleanup: ActiveCleanup?
    /// Set by `cancelAllForTermination`, which has already cleaned up (or placed) the running
    /// job's files; the job's own post-run handling then leaves the files alone.
    @ObservationIgnored private var isTerminating = false
    @ObservationIgnored private let runner: any CommandRunner
    @ObservationIgnored private let makeContext: (JobOptions) throws -> JobContext
    @ObservationIgnored private let files: JobFiles

    /// - Parameters:
    ///   - makeContext: resolves binaries and settings when a job starts (so Settings
    ///     changes apply to queued jobs). Throw `JobSetupError` to fail the job.
    init(runner: any CommandRunner, makeContext: @escaping (JobOptions) throws -> JobContext,
         files: JobFiles = .live) {
        self.runner = runner
        self.makeContext = makeContext
        self.files = files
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
    ///
    /// While a finished download is being compressed, quitting keeps the download: the partial
    /// encode is deleted and the download moves into place (one rename), like a cancel then.
    func cancelAllForTermination(timeout: TimeInterval = 3) {
        let cleanup = activeCleanup
        isTerminating = true
        for job in jobs where job.status == .queued { job.markCancelled() }
        currentJob?.cancelRequested = true
        // Not task cancellation: that only signals the CLI right away if the task happens to be
        // suspended inside the stream's `next()`, and quitting can't wait for it to get there.
        runner.terminateAll(timeout: timeout)
        guard let cleanup else { return }
        if let temp = cleanup.temp { try? files.remove(temp) }
        if let compressing = cleanup.compressing {
            if files.exists(compressing.encode) { try? files.remove(compressing.encode) }
            if files.exists(compressing.source) {
                _ = try? place(compressing.source, at: compressing.destination, policy: compressing.policy)
            }
            return
        }
        let written = cleanup.job.cliRenamedOutput ?? cleanup.staging
        if files.exists(written) { try? files.remove(written) }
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

        // The CLI writes to a staging file of this job's own, next to the destination, and the
        // file moves to its real name only once the CLI succeeds. So a cancel or failure never
        // touches a file at the destination (Replace swaps the original out only on success),
        // and the CLI never sees the real name: it pastes paths into an FFmpeg argument string,
        // where a `"` from a title split the path and wrote (or overwrote) a different file.
        let destination = job.options.outputURL
        do {
            try files.createDirectory(destination.deletingLastPathComponent())
        } catch {
            job.markFailed("Couldn't create the output folder: \(error.localizedDescription)")
            return
        }
        let staging = FileNamer.stagingURL(for: destination, jobID: job.id)

        // VOD segments can be gigabytes; give the CLI a per-job cache we always delete,
        // because a cancelled (killed) CLI never cleans up its own.
        var jobTemp: URL?
        if case .video = job.options, let root = context.jobTempRoot {
            let dir = root.appending(path: job.id.uuidString, directoryHint: .isDirectory)
            if (try? files.createDirectory(dir)) != nil { jobTemp = dir }
        }
        activeCleanup = ActiveCleanup(job: job, staging: staging, temp: jobTemp)
        defer {
            activeCleanup = nil
            if let jobTemp { try? files.remove(jobTemp) }
        }

        let ffmpeg = job.options.needsFFmpeg ? context.ffmpegURL : nil
        func arguments(output: URL, collision: CollisionPolicy) -> [String] {
            CLIArgumentBuilder.arguments(for: job.options.withOutputURL(output), ffmpegURL: ffmpeg, collision: collision,
                                         tempDirectory: jobTemp, threads: context.downloadThreads)
        }
        // The staging name is this job's own, so Overwrite is always right for it; the user's
        // policy applies when the file moves into place.
        let request = CommandRequest(executableURL: context.cliURL,
                                     arguments: arguments(output: staging, collision: .overwrite),
                                     workingDirectory: context.workingDirectory)
        // "Copy Command" shows what someone would run by hand: the real name and their policy.
        job.recordCommand(CommandRequest(executableURL: context.cliURL,
                                         arguments: arguments(output: destination, collision: context.collision)))

        currentRequestID = request.id
        defer { currentRequestID = nil }
        var exitCode: Int32?
        var runError: Error?
        do {
            for try await event in runner.run(request) {
                switch event {
                case .stdout(let line): job.handle(line, isStderr: false)
                case .stderr(let line): job.handle(line, isStderr: true)
                case .exited(let code): exitCode = code
                }
            }
        } catch {
            runError = error
        }

        let written = job.cliRenamedOutput ?? staging
        if isTerminating {
            // `cancelAllForTermination` already dealt with the files.
            job.markCancelled()
        } else if exitCode == 0 {
            // Finished on its own: the CLI exits 143 on SIGTERM, so 0 means the download was
            // complete even if a cancel arrived while its last output was still draining.
            await finishSucceeded(job, written: written, destination: destination, context: context)
        } else if job.cancelRequested || Task.isCancelled {
            if files.exists(written), (try? files.remove(written)) != nil {
                job.note("Removed the partial file.")
            }
            job.markCancelled()
        } else {
            keepIncomplete(job, written: written, destination: destination)
            if let runError {
                job.markFailed(runError.localizedDescription)
            } else {
                job.finish(exitCode: exitCode)
            }
        }
    }

    /// Moves a finished download into place, compressing it first when the job asks for it.
    /// The CLI can exit 0 without writing anything (chat render ignores FFmpeg's exit status),
    /// so an empty or missing file is a failure.
    private func finishSucceeded(_ job: DownloadJob, written: URL, destination: URL, context: JobContext) async {
        guard let size = files.size(written), size > 0 else {
            if files.exists(written) { try? files.remove(written) }
            job.markFailed("TwitchDownloaderCLI reported success but didn't write \(destination.lastPathComponent).",
                           exitCode: 0)
            return
        }
        var file = written
        var compressionFailure: String?
        if case .video(let video) = job.options, let quality = video.compression {
            let outcome = await compress(job, source: written, destination: destination, quality: quality,
                                         context: context)
            if isTerminating {
                // `cancelAllForTermination` already placed the download and deleted the encode.
                job.markCancelled()
                return
            }
            switch outcome {
            case .compressed(let encoded): file = encoded
            case .keptOriginal: break
            case .failed(let message): compressionFailure = message
            }
        }
        do {
            job.outputURL = try place(file, at: destination, policy: context.collision)
            if let compressionFailure {
                job.markFailed("Downloaded, but compression failed (\(compressionFailure)). Kept the uncompressed file.",
                               exitCode: 0)
            } else {
                job.finish(exitCode: 0)
            }
        } catch {
            job.outputURL = file
            job.markFailed("Downloaded, but couldn't move it into place (\(error.localizedDescription)). "
                + "It's at \(file.path(percentEncoded: false)).", exitCode: 0)
        }
    }

    private enum CompressionOutcome {
        /// The smaller encode, ready to move into place; the download is gone.
        case compressed(URL)
        /// The download stays as it is (cancelled, or the encode wasn't smaller); the job says why.
        case keptOriginal
        /// The download stays as it is and the job fails with this message.
        case failed(String)
    }

    /// Re-encodes the finished download (`source`, the CLI's staging file) to a second
    /// job-owned file next to it, `<name>.compressing-<id>.mp4`. Neither name is the
    /// destination, so whatever happens here, nothing at the destination is touched.
    ///
    /// A cancel (before or during the encode) keeps the download: it already finished, and a
    /// long VOD shouldn't be lost to cancelling the optional step. ffmpeg exits 255 on SIGTERM,
    /// so as with the CLI, only an exit code of 0 means the encode completed.
    private func compress(_ job: DownloadJob, source: URL, destination: URL, quality: CompressionQuality,
                          context: JobContext) async -> CompressionOutcome {
        guard !job.cancelRequested else {
            job.endCompressing(result: nil, note: "Not compressed: cancelled")
            job.note("Cancelled before compressing; kept the uncompressed download.")
            return .keptOriginal
        }
        guard let ffmpegURL = context.ffmpegURL else { return .failed("ffmpeg wasn't found") }
        let encode = FileNamer.stagingURL(for: destination, jobID: job.id, tag: "compressing")
        activeCleanup?.compressing = (source, encode, destination, context.collision)
        defer { activeCleanup?.compressing = nil }

        let request = CommandRequest(executableURL: ffmpegURL,
                                     arguments: FFmpegArgumentBuilder.compress(input: source, output: encode,
                                                                               quality: quality),
                                     workingDirectory: context.workingDirectory)
        job.beginCompressing()
        job.note("$ " + request.displayString)
        currentRequestID = request.id
        var exitCode: Int32?
        var runError: Error?
        do {
            for try await event in runner.run(request) {
                switch event {
                case .stdout(let line): job.handleFFmpeg(line, isStderr: false)
                case .stderr(let line): job.handleFFmpeg(line, isStderr: true)
                case .exited(let code): exitCode = code
                }
            }
        } catch {
            runError = error
        }
        guard !isTerminating else {
            job.endCompressing(result: nil)
            return .keptOriginal
        }

        let sourceSize = files.size(source) ?? 0
        if exitCode == 0, let encodedSize = files.size(encode), encodedSize > 0 {
            guard encodedSize < sourceSize else {
                try? files.remove(encode)
                let sizes = CompressionResult(originalBytes: Int64(sourceSize), compressedBytes: Int64(encodedSize))
                job.endCompressing(result: nil, note: "Not compressed: the compressed file wasn't smaller")
                job.note("The compressed file wasn't smaller than the download (\(sizes.summary)); kept the original.")
                return .keptOriginal
            }
            let result = CompressionResult(originalBytes: Int64(sourceSize), compressedBytes: Int64(encodedSize))
            do {
                try files.remove(source)
            } catch {
                job.note("Couldn't delete the uncompressed download at \(source.path(percentEncoded: false)): "
                    + error.localizedDescription)
            }
            job.endCompressing(result: result)
            job.note(result.summary + ".")
            return .compressed(encode)
        }

        if files.exists(encode) { try? files.remove(encode) }
        if exitCode != 0, job.cancelRequested || Task.isCancelled {
            job.endCompressing(result: nil, note: "Not compressed: cancelled")
            job.note("Compression cancelled; kept the uncompressed download.")
            return .keptOriginal
        }
        job.endCompressing(result: nil)
        if let runError { return .failed(runError.localizedDescription) }
        if exitCode == 0 { return .failed("ffmpeg reported success but didn't write the compressed file") }
        if let lastError = job.lastFFmpegError { return .failed(lastError) }
        return .failed("ffmpeg exited with code \(exitCode.map { String($0) } ?? "unknown")")
    }

    private struct ActiveCleanup {
        var job: DownloadJob
        var staging: URL
        var temp: URL?
        /// While ffmpeg compresses the finished download (`source`) into `encode`: on quit, the
        /// download moves into place under the user's policy and the encode goes.
        var compressing: (source: URL, encode: URL, destination: URL, policy: CollisionPolicy)?
    }

    /// Keep Both picks a free name now (" (1)"); Replace swaps the existing file out only now.
    private func place(_ file: URL, at destination: URL, policy: CollisionPolicy) throws -> URL {
        if policy == .overwrite, files.exists(destination) {
            try files.replace(destination, file)
            return destination
        }
        var target = OutputPathResolver.resolve(destination, policy: .rename, fileExists: files.exists)
        do {
            try files.move(file, target)
        } catch {
            // Something took the name between the check and the move: pick again, once.
            guard files.exists(target) else { throw error }
            target = OutputPathResolver.resolve(destination, policy: .rename, fileExists: files.exists)
            try files.move(file, target)
        }
        return target
    }

    /// A failed job keeps what the CLI wrote, for inspection, as "<name> (incomplete).<ext>"
    /// (Keep Both naming, so it never replaces anything). Nothing worth keeping is deleted.
    private func keepIncomplete(_ job: DownloadJob, written: URL, destination: URL) {
        guard files.exists(written) else { return }
        guard let size = files.size(written), size > 0 else {
            try? files.remove(written)
            return
        }
        let target = OutputPathResolver.resolve(FileNamer.incompleteURL(for: destination), policy: .rename,
                                                fileExists: files.exists)
        if (try? files.move(written, target)) != nil {
            job.outputURL = target
            job.note("Kept the incomplete file as \(target.path(percentEncoded: false)).")
        } else {
            job.outputURL = written
        }
    }
}
