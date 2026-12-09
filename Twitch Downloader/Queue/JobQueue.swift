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
    /// Called once after a running job finishes. Quit reports a failed job here if the user
    /// leaves its files for recovery. Queued cancellations never reach it.
    @ObservationIgnored var onJobFinished: ((DownloadJob) -> Void)?

    @ObservationIgnored private var currentTask: Task<Void, Never>?
    /// The running job's CLI run, once launched; what `cancel` asks the runner to terminate.
    @ObservationIgnored private var currentRequestID: UUID?
    /// What the running job would clean up after a cancel; used when the app quits, because
    /// the async cleanup after the cancel never gets to run then.
    @ObservationIgnored private var activeCleanup: ActiveCleanup?
    /// Set by `cancelAllForTermination`: no job starts while the app quits. Cleared if the user
    /// chooses to stay open after all (`stopForQuit`).
    @ObservationIgnored private var isQuitting = false
    /// Jobs that quitting stopped and whose files it dealt with (cleaned up or placed); their
    /// own post-run handling then leaves the files alone.
    @ObservationIgnored private var stoppedByQuit: Set<DownloadJob.ID> = []
    /// File work for the stopped job that failed while quitting, kept for a retry.
    @ObservationIgnored private var quitCleanup: QuitCleanup?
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

    /// The output this job retained and can still reveal in Finder.
    func revealableOutput(for job: DownloadJob) -> URL? {
        guard job.status.isFinished, job.status != .cancelled,
              let output = job.retainedOutputURL, files.exists(output) else { return nil }
        return output
    }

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
    /// waits (at most `timeout`) for them to exit, then deals with the running job's files,
    /// since the asynchronous cleanup never runs while the app exits:
    /// - while downloading, its segment cache and partial output are deleted;
    /// - while compressing, the finished download moves into place (under the user's collision
    ///   policy, like a cancel then) and the partial encode is deleted.
    ///
    /// The runner is shared with `InfoFetcher`, so this also stops a running Get Info.
    ///
    /// - Returns: the file work that failed, each with the exact path left behind; empty when
    ///   everything was done. `stopForQuit` shows these and can retry them. Calling this again
    ///   (`applicationWillTerminate` after `stopForQuit`) does nothing.
    @discardableResult
    func cancelAllForTermination(timeout: TimeInterval = 3) -> [String] {
        guard !isQuitting else { return [] }
        isQuitting = true
        for job in jobs where job.status == .queued { job.markCancelled() }
        if let currentJob {
            currentJob.cancelRequested = true
            stoppedByQuit.insert(currentJob.id)
        }
        // Not task cancellation: that only signals the CLI right away if the task happens to be
        // suspended inside the stream's `next()`, and quitting can't wait for it to get there.
        runner.terminateAll(timeout: timeout)
        guard let cleanup = activeCleanup else { return [] }
        activeCleanup = nil
        // A cache left behind goes with the next launch's sweep (`JobTempFolders`).
        if let temp = cleanup.temp { try? files.remove(temp) }
        if let compressing = cleanup.compressing {
            quitCleanup = QuitCleanup(job: cleanup.job,
                                      placement: (compressing.source, compressing.destination, compressing.policy),
                                      keepsDownload: true,
                                      removals: [(compressing.encode, "the partial compressed file")])
        } else {
            quitCleanup = QuitCleanup(job: cleanup.job, placement: nil, keepsDownload: false,
                                      removals: [(cleanup.job.cliRenamedOutput ?? cleanup.staging,
                                                  "the partial download")])
        }
        return runQuitCleanup()
    }

    /// What to do when quitting couldn't deal with the running job's files.
    nonisolated enum QuitChoice: Sendable {
        /// Try the steps that failed again.
        case retry
        /// Don't quit. The job ends failed, saying where its files are, and the queue runs again.
        case stayOpen
        /// Quit and leave the files where they are; the job's history entry says where.
        case quitAnyway
    }

    /// Quitting, as `AppDelegate` does it: `cancelAllForTermination`, then, for as long as some of
    /// the running job's file work fails (a locked file, a full disk), `ask` decides what to do
    /// about the problems it's given, which name the exact paths left behind.
    ///
    /// Retry repeats only the steps that failed: a download already moved into place (under Keep
    /// Both, as `name (1).mp4`) is never placed again. Stay Open and Quit Anyway end the job as
    /// failed with those paths and record it, so the queue row and history say where the file is.
    ///
    /// - Returns: whether the app should quit.
    func stopForQuit(timeout: TimeInterval = 3, ask: ([String]) -> QuitChoice) -> Bool {
        var problems = cancelAllForTermination(timeout: timeout)
        while !problems.isEmpty {
            switch ask(problems) {
            case .retry:
                problems = runQuitCleanup()
            case .quitAnyway:
                giveUpQuitCleanup(problems)
                return true
            case .stayOpen:
                giveUpQuitCleanup(problems)
                isQuitting = false
                startNextIfIdle()
                return false
            }
        }
        return true
    }

    /// The quit file work still pending. A step that fails stays pending (and is reported); one
    /// that succeeds is never repeated.
    private func runQuitCleanup() -> [String] {
        guard var work = quitCleanup else { return [] }
        let download = work.placement?.source ?? work.job.retainedOutputURL
        if let download, (files.size(download) ?? 0) <= 0 {
            return quitPlacementProblems("Couldn't find a non-empty download at \(display(download)).", work)
        }
        if let placement = work.placement {
            do {
                let placed = try place(placement.source, at: placement.destination, policy: placement.policy)
                work.job.retainedOutputURL = placed
                work.job.note("Quitting: kept the uncompressed download as \(display(placed)).")
                work.placement = nil
            } catch {
                let location = files.exists(placement.source)
                    ? "It's at \(display(placement.source))."
                    : "Expected it at \(display(placement.source))."
                return quitPlacementProblems(
                    "Couldn't move the download into place (\(error.localizedDescription)). \(location)", work)
            }
        }

        var problems: [String] = []
        var stillThere: [(url: URL, name: String)] = []
        for removal in work.removals where files.exists(removal.url) {
            do {
                try files.remove(removal.url)
            } catch {
                stillThere.append(removal)
                let detail = "\(removal.name) at \(display(removal.url)) (\(error.localizedDescription))."
                if let placed = work.job.retainedOutputURL {
                    problems.append("Saved the uncompressed file to \(display(placed)), but couldn't remove \(detail)")
                } else {
                    problems.append("Couldn't remove \(detail)")
                }
            }
        }
        work.removals = stillThere
        quitCleanup = problems.isEmpty ? nil : work
        return problems
    }

    /// A failed placement leaves both the placement and its dependent removals pending.
    private func quitPlacementProblems(_ problem: String, _ work: QuitCleanup) -> [String] {
        var problems = [problem]
        for removal in work.removals where files.exists(removal.url) {
            problems.append("Kept \(removal.name) at \(display(removal.url)).")
        }
        return problems
    }

    /// Stay Open or Quit Anyway with file work undone: the job ends failed and is recorded, so
    /// its queue row and history entry point at the file and list what's left to tidy up.
    private func giveUpQuitCleanup(_ problems: [String]) {
        guard let work = quitCleanup else { return }
        quitCleanup = nil
        let download = work.placement?.source ?? work.job.retainedOutputURL
        let remainingDownload = download.flatMap { (files.size($0) ?? 0) > 0 ? $0 : nil }
        work.job.retainedOutputURL = remainingDownload ?? work.removals.first { files.exists($0.url) }?.url
        work.job.markFailed("Interrupted by quitting. " + problems.joined(separator: " "),
                            exitCode: work.keepsDownload ? 0 : nil)
        // Quit may exit before the task resumes. Record the recovery path while the app is open.
        onJobFinished?(work.job)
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
        guard !isQuitting, currentJob == nil, let next = jobs.first(where: { $0.status == .queued }) else { return }
        currentJob = next
        next.markRunning()
        currentTask = Task {
            await self.execute(next)
            if self.stoppedByQuit.remove(next.id) == nil {
                self.onJobFinished?(next)
            }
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
            if !stoppedByQuit.contains(job.id), let jobTemp { try? files.remove(jobTemp) }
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
        if stoppedByQuit.contains(job.id) {
            finishStoppedByQuit(job)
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
        var file = FinishedFile(keep: written)
        if case .video(let video) = job.options, let quality = video.compression {
            guard let compressed = await compress(job, source: written, destination: destination, quality: quality,
                                                  context: context) else {
                finishStoppedByQuit(job)
                return
            }
            file = compressed
        }
        settle(job, file, destination: destination, policy: context.collision)
    }

    /// Quitting stopped this job and dealt with its files (`cancelAllForTermination`). If that
    /// went wrong, `stopForQuit` may already have ended the job saying where the files are.
    private func finishStoppedByQuit(_ job: DownloadJob) {
        if !job.status.isFinished { job.markCancelled() }
    }

    /// A finished download, compressed or not: which file moves into place, which copy goes,
    /// and what the job says about it.
    private struct FinishedFile {
        /// Moves into place.
        var keep: URL
        /// The other copy. It's deleted only once `keep` is in place, because until then it's the
        /// fallback (the compressed file moving into place can fail, e.g. on a locked destination).
        var discard: URL?
        /// What messages call `discard` ("the uncompressed download").
        var discardName = ""
        /// Both sizes when `keep` is the encode. Shown only once the download is really gone.
        var result: CompressionResult?
        /// Why the download was kept uncompressed ("Not compressed: cancelled").
        var note: String?
        /// Why compression failed. The job then fails, with the download saved.
        var failure: String?
    }

    static let cancelledNote = "Not compressed: cancelled"

    /// Re-encodes the finished download (`source`, the CLI's staging file) to a second
    /// job-owned file next to it, `<name>.compressing-<id>.mp4`. Neither name is the
    /// destination, so whatever happens here, nothing at the destination is touched; `settle`
    /// moves the chosen file into place afterwards.
    ///
    /// A cancel (before or during the encode) keeps the download: it already finished, and a
    /// long VOD shouldn't be lost to cancelling the optional step. ffmpeg exits 255 on SIGTERM,
    /// so as with the CLI, only an exit code of 0 means the encode completed.
    ///
    /// - Returns: nil if quitting stopped the encode and dealt with the files itself.
    private func compress(_ job: DownloadJob, source: URL, destination: URL, quality: CompressionQuality,
                          context: JobContext) async -> FinishedFile? {
        var original = FinishedFile(keep: source)
        guard !job.cancelRequested else {
            job.note("Cancelled before compressing; kept the uncompressed download.")
            original.note = Self.cancelledNote
            return original
        }
        guard let ffmpegURL = context.ffmpegURL else {
            original.failure = "ffmpeg wasn't found"
            return original
        }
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
        job.endCompressing()
        guard !stoppedByQuit.contains(job.id) else { return nil }

        // Unless the encode is what's kept, it's the copy that goes (a partial one, after a cancel).
        original.discard = encode
        original.discardName = "the partial compressed file"
        let sourceSize = files.size(source) ?? 0
        if exitCode == 0, let encodedSize = files.size(encode), encodedSize > 0 {
            let sizes = CompressionResult(originalBytes: Int64(sourceSize), compressedBytes: Int64(encodedSize))
            guard encodedSize < sourceSize else {
                job.note("The compressed file wasn't smaller than the download (\(sizes.summary)); kept the original.")
                original.note = "Not compressed: the compressed file wasn't smaller"
                original.discardName = "the unused compressed file"
                return original
            }
            return FinishedFile(keep: encode, discard: source, discardName: "the uncompressed download", result: sizes)
        }
        if exitCode != 0, job.cancelRequested || Task.isCancelled {
            job.note("Compression cancelled; kept the uncompressed download.")
            original.note = Self.cancelledNote
            return original
        }
        original.failure = if let runError {
            runError.localizedDescription
        } else if exitCode == 0 {
            "ffmpeg reported success but didn't write the compressed file"
        } else if let lastError = job.lastFFmpegError {
            lastError
        } else {
            "ffmpeg exited with code \(exitCode.map { String($0) } ?? "unknown")"
        }
        return original
    }

    /// Moves the kept file into place, then deletes the other copy, in that order: if the move
    /// fails, the other copy is still there. A file operation that fails never costs the
    /// download, and never passes for success: the job fails (exit code 0, the download itself
    /// worked) naming the exact path of every file left behind, and points at the usable one.
    /// Savings are shown only once the uncompressed download is really gone.
    private func settle(_ job: DownloadJob, _ file: FinishedFile, destination: URL, policy: CollisionPolicy) {
        let placed: URL
        do {
            placed = try place(file.keep, at: destination, policy: policy)
        } catch {
            let reason = error.localizedDescription
            var message = if file.result != nil {
                "Downloaded and compressed, but couldn't move the compressed file into place (\(reason))."
            } else if let failure = file.failure {
                "Downloaded, but compression failed (\(failure)), and the download couldn't be moved into place (\(reason))."
            } else {
                "Downloaded, but couldn't move it into place (\(reason))."
            }
            if files.exists(file.keep) {
                job.retainedOutputURL = file.keep
                message += " It's at \(display(file.keep))."
            } else {
                message += " Expected it at \(display(file.keep))."
            }
            if let leftover = file.discard, files.exists(leftover) {
                job.retainedOutputURL = job.retainedOutputURL ?? leftover
                message += " Kept \(file.discardName) at \(display(leftover))."
            }
            job.markFailed(message, exitCode: 0)
            return
        }
        job.retainedOutputURL = placed

        let leftover = removeDiscard(file)
        if let failure = file.failure {
            job.markFailed("Downloaded, but compression failed (\(failure)). Saved the uncompressed file to "
                + display(placed) + (leftover.map { ", but couldn't remove \($0)." } ?? "."), exitCode: 0)
        } else if let leftover {
            let saved = file.result == nil ? "Saved to" : "Saved the compressed file to"
            let advice = file.result == nil ? "" : " Delete it to free up the space."
            job.markFailed("\(saved) \(display(placed)), but couldn't remove \(leftover).\(advice)", exitCode: 0)
        } else {
            if let result = file.result { job.note(result.summary + ".") }
            job.recordCompression(result: file.result, note: file.note)
            job.finish(exitCode: 0)
        }
    }

    /// Deletes `file.discard`. On failure, returns "<what it is> at <path> (<reason>)".
    private func removeDiscard(_ file: FinishedFile) -> String? {
        guard let discard = file.discard, files.exists(discard) else { return nil }
        do {
            try files.remove(discard)
            return nil
        } catch {
            return "\(file.discardName) at \(display(discard)) (\(error.localizedDescription))"
        }
    }

    private struct ActiveCleanup {
        var job: DownloadJob
        var staging: URL
        var temp: URL?
        /// While ffmpeg compresses the finished download (`source`) into `encode`: on quit, the
        /// download moves into place under the user's policy and the encode goes.
        var compressing: (source: URL, encode: URL, destination: URL, policy: CollisionPolicy)?
    }

    /// Quitting's file work for the job it stopped. Each step stays until it succeeds, so a
    /// retry repeats only what failed.
    private struct QuitCleanup {
        var job: DownloadJob
        /// While compressing: the finished download, to move into place (once).
        var placement: (source: URL, destination: URL, policy: CollisionPolicy)?
        /// The download itself had finished (the compress step), so it's kept, not deleted.
        var keepsDownload: Bool
        /// Partial files to delete, with what messages call them.
        var removals: [(url: URL, name: String)]
    }

    private func display(_ url: URL) -> String { url.path(percentEncoded: false) }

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
            job.retainedOutputURL = target
            job.note("Kept the incomplete file as \(target.path(percentEncoded: false)).")
        } else {
            job.retainedOutputURL = written
        }
    }
}
