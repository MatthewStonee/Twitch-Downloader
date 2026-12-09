import Foundation
@testable import Twitch_Downloader

/// Scripted `CommandRunner` for tests. Each `run` consumes the next script.
final class FakeCommandRunner: CommandRunner, @unchecked Sendable {

    enum Script: Sendable {
        /// Emit these events, then finish.
        case events([CommandEvent])
        /// Emit these events, then stay open until terminated (→ `.exited(143)`, like the CLI
        /// on SIGTERM) or until the consumer cancels.
        case hangAfter([CommandEvent])
        /// Emit these events, then stay open until the test calls `exit(_:)`, even after a
        /// terminate: a process that takes its time to die (or finishes on its own).
        case runUntilExit([CommandEvent])
        /// Fail immediately, like a launch error.
        case failure(CommandRunnerError)
    }

    private let lock = NSLock()
    private var scripts: [Script]
    private var _requests: [CommandRequest] = []
    private var _cancellations = 0
    private var _terminations: [UUID] = []
    private var _terminateAllCalls = 0
    /// Open runs: how to end each one, and whether a terminate ends it.
    private var open: [UUID: (continuation: AsyncThrowingStream<CommandEvent, Error>.Continuation, endsOnTerminate: Bool)] = [:]

    init(_ scripts: [Script]) {
        self.scripts = scripts
    }

    convenience init(_ scripts: Script...) {
        self.init(scripts)
    }

    /// Called for every run before its script plays, e.g. to create the `--output` file like
    /// the real CLI does.
    var onRun: (@Sendable (CommandRequest) -> Void)?

    var requests: [CommandRequest] { lock.withLock { _requests } }
    /// Streams the consumer cancelled (task cancellation rather than `terminate`).
    var cancellations: Int { lock.withLock { _cancellations } }
    var terminations: [UUID] { lock.withLock { _terminations } }
    var terminateAllCalls: Int { lock.withLock { _terminateAllCalls } }

    func run(_ request: CommandRequest) -> AsyncThrowingStream<CommandEvent, Error> {
        let script: Script = lock.withLock {
            _requests.append(request)
            return scripts.isEmpty ? .events([.exited(0)]) : scripts.removeFirst()
        }
        if case .failure = script {} else { onRun?(request) }
        return AsyncThrowingStream { continuation in
            switch script {
            case .events(let events):
                events.forEach { continuation.yield($0) }
                continuation.finish()
            case .hangAfter(let events), .runUntilExit(let events):
                events.forEach { continuation.yield($0) }
                let endsOnTerminate = if case .hangAfter = script { true } else { false }
                lock.withLock { open[request.id] = (continuation, endsOnTerminate) }
                continuation.onTermination = { [weak self] termination in
                    guard let self else { return }
                    self.lock.withLock {
                        self.open[request.id] = nil
                        if case .cancelled = termination { self._cancellations += 1 }
                    }
                }
            case .failure(let error):
                continuation.finish(throwing: error)
            }
        }
    }

    func terminate(_ requestID: UUID) {
        let run = lock.withLock {
            _terminations.append(requestID)
            return open[requestID]
        }
        guard let run, run.endsOnTerminate else { return }
        run.continuation.yield(.exited(143))
        run.continuation.finish()
    }

    func terminateAll(timeout: TimeInterval) {
        let runs = lock.withLock {
            _terminateAllCalls += 1
            return Array(open.values)
        }
        for run in runs {
            run.continuation.yield(.exited(143))
            run.continuation.finish()
        }
    }

    /// Sends more events on every open run without ending it: output a process still prints
    /// after a terminate, while it stops (ffmpeg's last `-progress` block, say).
    func emit(_ events: [CommandEvent]) {
        let runs = lock.withLock { Array(open.values) }
        for run in runs { events.forEach { run.continuation.yield($0) } }
    }

    /// Ends every `.runUntilExit` (and `.hangAfter`) run with `code`, as if the process exited.
    func exit(_ code: Int32) {
        let runs = lock.withLock { Array(open.values) }
        for run in runs {
            run.continuation.yield(.exited(code))
            run.continuation.finish()
        }
    }
}
