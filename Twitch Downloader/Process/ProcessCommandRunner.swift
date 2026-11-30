import Darwin
import Foundation

/// Runs commands with Foundation's `Process`.
///
/// - stdin is `/dev/null`, so a CLI prompt gets EOF instead of hanging forever.
/// - stdout and stderr are read as they arrive and split into lines (`\r` or `\n`).
/// - The stream finishes only after both pipes reach EOF *and* the process exits, so
///   the last lines are never lost.
/// - On cancel: SIGTERM to the process and its descendants (the CLI runs ffmpeg as a
///   child), then SIGKILL after a grace period.
nonisolated final class ProcessCommandRunner: CommandRunner {
    let killGracePeriod: TimeInterval
    /// How long to keep waiting for pipe EOF after the process exits. A grandchild
    /// that inherited the pipe could otherwise hold the stream open.
    let drainTimeout: TimeInterval

    init(killGracePeriod: TimeInterval = 3, drainTimeout: TimeInterval = 2) {
        self.killGracePeriod = killGracePeriod
        self.drainTimeout = drainTimeout
    }

    func run(_ request: CommandRequest) -> AsyncThrowingStream<CommandEvent, Error> {
        let killGracePeriod = killGracePeriod
        let drainTimeout = drainTimeout
        return AsyncThrowingStream(bufferingPolicy: .unbounded) { continuation in
            let process = Process()
            process.executableURL = request.executableURL
            process.arguments = request.arguments
            if let directory = request.workingDirectory { process.currentDirectoryURL = directory }
            if let environment = request.environment { process.environment = environment }
            process.standardInput = FileHandle.nullDevice

            let stdoutPipe = Pipe()
            let stderrPipe = Pipe()
            process.standardOutput = stdoutPipe
            process.standardError = stderrPipe

            let collector = OutputCollector(
                continuation: continuation,
                handles: [stdoutPipe.fileHandleForReading, stderrPipe.fileHandleForReading]
            )

            stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
                let data = handle.availableData
                if data.isEmpty { collector.endOfFile(.stdout) } else { collector.receive(data, from: .stdout) }
            }
            stderrPipe.fileHandleForReading.readabilityHandler = { handle in
                let data = handle.availableData
                if data.isEmpty { collector.endOfFile(.stderr) } else { collector.receive(data, from: .stderr) }
            }
            process.terminationHandler = { finished in
                collector.processExited(Self.exitCode(of: finished))
                DispatchQueue.global().asyncAfter(deadline: .now() + drainTimeout) {
                    collector.forceFinish()
                }
            }
            continuation.onTermination = { termination in
                if case .cancelled = termination {
                    ProcessTerminator.terminate(process, gracePeriod: killGracePeriod)
                }
            }

            do {
                try process.run()
            } catch {
                collector.abandon()
                continuation.finish(throwing: CommandRunnerError.launchFailed(error.localizedDescription))
            }
        }
    }

    /// Shell convention: a signal death is 128 + signal number.
    static func exitCode(of process: Process) -> Int32 {
        process.terminationReason == .uncaughtSignal ? 128 + process.terminationStatus : process.terminationStatus
    }
}

/// Thread-safe glue between the pipe callbacks and the async stream.
nonisolated private final class OutputCollector: @unchecked Sendable {
    enum Source { case stdout, stderr }

    private let lock = NSLock()
    private let continuation: AsyncThrowingStream<CommandEvent, Error>.Continuation
    private let handles: [FileHandle]
    private var stdoutLines = LineSplitter()
    private var stderrLines = LineSplitter()
    private var openPipes: Set<Source> = [.stdout, .stderr]
    private var exitCode: Int32?
    private var finished = false

    init(continuation: AsyncThrowingStream<CommandEvent, Error>.Continuation, handles: [FileHandle]) {
        self.continuation = continuation
        self.handles = handles
    }

    func receive(_ data: Data, from source: Source) {
        lock.withLock {
            guard !finished else { return }
            switch source {
            case .stdout: stdoutLines.append(data).forEach { continuation.yield(.stdout($0)) }
            case .stderr: stderrLines.append(data).forEach { continuation.yield(.stderr($0)) }
            }
        }
    }

    func endOfFile(_ source: Source) {
        lock.withLock {
            guard !finished, openPipes.contains(source) else { return }
            flush(source)
            openPipes.remove(source)
            finishIfComplete()
        }
    }

    func processExited(_ code: Int32) {
        lock.withLock {
            exitCode = code
            finishIfComplete()
        }
    }

    /// Called after the drain timeout: stop waiting for EOF.
    func forceFinish() {
        lock.withLock {
            guard !finished else { return }
            openPipes.forEach(flush)
            openPipes.removeAll()
            finishIfComplete()
        }
    }

    /// Launch failed: detach the handlers so the pipes can be released.
    func abandon() {
        lock.withLock {
            finished = true
            handles.forEach { $0.readabilityHandler = nil }
        }
    }

    private func flush(_ source: Source) {
        switch source {
        case .stdout: stdoutLines.finish().forEach { continuation.yield(.stdout($0)) }
        case .stderr: stderrLines.finish().forEach { continuation.yield(.stderr($0)) }
        }
    }

    private func finishIfComplete() {
        guard !finished, openPipes.isEmpty, let exitCode else { return }
        finished = true
        handles.forEach { $0.readabilityHandler = nil }
        continuation.yield(.exited(exitCode))
        continuation.finish()
    }
}

/// Stops a process tree: SIGTERM first, SIGKILL after a grace period.
nonisolated enum ProcessTerminator {

    static func terminate(_ process: Process, gracePeriod: TimeInterval) {
        guard process.isRunning else { return }
        let pid = process.processIdentifier
        let children = descendants(of: pid)
        children.forEach { kill($0, SIGTERM) }
        kill(pid, SIGTERM)

        DispatchQueue.global().asyncAfter(deadline: .now() + gracePeriod) {
            for child in children where kill(child, 0) == 0 { kill(child, SIGKILL) }
            if process.isRunning { kill(pid, SIGKILL) }
        }
    }

    /// All descendant pids, depth first, via libproc.
    static func descendants(of root: pid_t) -> [pid_t] {
        var result: [pid_t] = []
        var pending = [root]
        while let parent = pending.popLast() {
            var buffer = [pid_t](repeating: 0, count: 512)
            let size = Int32(buffer.count * MemoryLayout<pid_t>.stride)
            guard proc_listchildpids(parent, &buffer, size) > 0 else { continue }
            // The kernel fills pids from the start of the zeroed buffer.
            let kids = buffer.filter { $0 > 0 }
            result += kids
            pending += kids
        }
        return result
    }
}
