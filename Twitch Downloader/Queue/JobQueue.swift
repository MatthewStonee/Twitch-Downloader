import Foundation
import Observation

/// What a job needs from the outside world at the moment it starts.
nonisolated struct JobContext: Sendable {
    var cliURL: URL
    var ffmpegURL: URL?
    var collision: CollisionPolicy
    var workingDirectory: URL?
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

    @ObservationIgnored private var currentTask: Task<Void, Never>?
    @ObservationIgnored private let runner: any CommandRunner
    @ObservationIgnored private let makeContext: (JobOptions) throws -> JobContext
    @ObservationIgnored private let fileExists: (URL) -> Bool
    @ObservationIgnored private let prepareDirectory: (URL) throws -> Void

    /// - Parameters:
    ///   - makeContext: resolves binaries and settings when a job starts (so Settings
    ///     changes apply to queued jobs). Throw `JobSetupError` to fail the job.
    init(
        runner: any CommandRunner,
        makeContext: @escaping (JobOptions) throws -> JobContext,
        fileExists: @escaping (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) },
        prepareDirectory: @escaping (URL) throws -> Void = {
            try FileManager.default.createDirectory(at: $0, withIntermediateDirectories: true)
        }
    ) {
        self.runner = runner
        self.makeContext = makeContext
        self.fileExists = fileExists
        self.prepareDirectory = prepareDirectory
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

    func cancel(_ job: DownloadJob) {
        switch job.status {
        case .queued:
            job.markCancelled()
        case .running where job === currentJob:
            job.cancelRequested = true
            currentTask?.cancel()
        default:
            break
        }
    }

    func cancelCurrent() {
        if let currentJob { cancel(currentJob) }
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
            self.currentJob = nil
            self.currentTask = nil
            self.startNextIfIdle()
        }
    }

    private func execute(_ job: DownloadJob) async {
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

        let request = CommandRequest(
            executableURL: context.cliURL,
            arguments: CLIArgumentBuilder.arguments(
                for: job.options.withOutputURL(output),
                ffmpegURL: job.options.needsFFmpeg ? context.ffmpegURL : nil,
                collision: context.collision
            ),
            workingDirectory: context.workingDirectory
        )
        job.recordCommand(request)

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

        if job.cancelRequested || Task.isCancelled {
            job.markCancelled()
        } else {
            job.finish(exitCode: exitCode)
        }
    }
}
