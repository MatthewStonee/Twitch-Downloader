import Darwin
import Foundation

/// Runs commands with Foundation's `Process`.
///
/// - stdin is `/dev/null`, so a CLI prompt gets EOF instead of hanging forever.
/// - stdout and stderr are read as they arrive and split into lines (`\r` or `\n`).
/// - The stream finishes only after both pipes reach EOF *and* the process exits, so
///   the last lines are never lost.
/// - `terminate(_:)` / stream cancellation: SIGTERM to the process tree (the CLI runs ffmpeg
///   as a child), then SIGKILL after a grace period. See `ProcessTerminator`.
nonisolated final class ProcessCommandRunner: CommandRunner {
    let killGracePeriod: TimeInterval
    /// How long to keep waiting for pipe EOF after the process exits. A grandchild
    /// that inherited the pipe could otherwise hold the stream open.
    let drainTimeout: TimeInterval
    /// Every run whose stream hasn't finished yet, for `terminate` and `terminateAll`.
    private let registry = ProcessRegistry()

    init(killGracePeriod: TimeInterval = 3, drainTimeout: TimeInterval = 2) {
        self.killGracePeriod = killGracePeriod
        self.drainTimeout = drainTimeout
    }

    func terminate(_ requestID: UUID) {
        guard let process = registry.process(for: requestID) else { return }
        ProcessTerminator.terminate(process, gracePeriod: killGracePeriod)
    }

    func terminateAll(timeout: TimeInterval) {
        ProcessTerminator.terminateAndWait(registry.all(), timeout: timeout)
    }

    func run(_ request: CommandRequest) -> AsyncThrowingStream<CommandEvent, Error> {
        let killGracePeriod = killGracePeriod
        let drainTimeout = drainTimeout
        let registry = registry
        let id = request.id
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

            // Registered until the stream finishes (not just until the process exits), so a
            // terminate during the drain window still reaches a child holding a pipe open.
            let collector = OutputCollector(
                continuation: continuation,
                handles: [stdoutPipe.fileHandleForReading, stderrPipe.fileHandleForReading],
                onFinish: { registry.remove(id) }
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

            // Before `run()`: a process that exits at once would otherwise finish (and
            // unregister) before it was registered.
            registry.add(process, for: id)
            do {
                try process.run()
            } catch {
                registry.remove(id)
                collector.abandon()
                continuation.finish(throwing: CommandRunnerError.launchFailed(
                    error.localizedDescription, program: request.executableURL.lastPathComponent))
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
    private let onFinish: @Sendable () -> Void

    init(continuation: AsyncThrowingStream<CommandEvent, Error>.Continuation, handles: [FileHandle],
         onFinish: @escaping @Sendable () -> Void) {
        self.continuation = continuation
        self.handles = handles
        self.onFinish = onFinish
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
        onFinish()
        continuation.yield(.exited(exitCode))
        continuation.finish()
    }
}

/// The runs a `ProcessCommandRunner` can still terminate.
nonisolated private final class ProcessRegistry: @unchecked Sendable {
    private let lock = NSLock()
    private var processes: [UUID: Process] = [:]

    func add(_ process: Process, for id: UUID) { lock.withLock { processes[id] = process } }
    func remove(_ id: UUID) { lock.withLock { processes[id] = nil } }
    func process(for id: UUID) -> Process? { lock.withLock { processes[id] } }
    func all() -> [Process] { lock.withLock { Array(processes.values) } }
}

/// Stops a process tree: SIGTERM first, SIGKILL after a grace period.
///
/// `Process` starts the CLI as the leader of a new process group, and its children (ffmpeg)
/// inherit the group. Signalling the group (`kill(-pid, …)`) therefore also reaches a child
/// that outlived the CLI and was re-parented to launchd, out of `proc_listchildpids`' reach.
/// The descendant walk still covers any child that moved to a group of its own.
nonisolated enum ProcessTerminator {

    static func terminate(_ process: Process, gracePeriod: TimeInterval) {
        let pid = process.processIdentifier
        guard pid > 0 else { return } // never launched
        // No `isRunning` guard: after the CLI exits, a child can still hold its pipes open.
        let children = descendants(of: pid)
        send(SIGTERM, to: process, children: children)

        DispatchQueue.global().asyncAfter(deadline: .now() + gracePeriod) {
            send(SIGKILL, to: process, children: children.filter(isAlive))
        }
    }

    /// For quitting: SIGTERM every tree, wait until they're all gone (at most `timeout`), then
    /// SIGKILL whatever is left. Blocks the caller, which is the point: the app is about to
    /// exit, and a SIGKILL scheduled for later would never run.
    static func terminateAndWait(_ processes: [Process], timeout: TimeInterval) {
        let trees = processes.filter { $0.processIdentifier > 0 }
            .map { (process: $0, children: descendants(of: $0.processIdentifier)) }
        guard !trees.isEmpty else { return }
        for tree in trees { send(SIGTERM, to: tree.process, children: tree.children) }

        func anyAlive() -> Bool {
            trees.contains { tree in
                tree.process.isRunning || groupExists(tree.process.processIdentifier)
                    || tree.children.contains(where: isAlive)
            }
        }
        let deadline = Date().addingTimeInterval(timeout)
        while anyAlive(), Date() < deadline { usleep(20_000) }
        for tree in trees { send(SIGKILL, to: tree.process, children: tree.children.filter(isAlive)) }
    }

    private static func send(_ signal: Int32, to process: Process, children: [pid_t]) {
        let pid = process.processIdentifier
        children.forEach { kill($0, signal) }
        kill(-pid, signal) // the group; ESRCH once it's empty
        if process.isRunning { kill(pid, signal) }
    }

    static func isAlive(_ pid: pid_t) -> Bool { kill(pid, 0) == 0 }
    static func groupExists(_ pgid: pid_t) -> Bool { kill(-pgid, 0) == 0 }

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
