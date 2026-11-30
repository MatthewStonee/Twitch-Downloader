import Foundation
@testable import Twitch_Downloader

/// Scripted `CommandRunner` for tests. Each `run` consumes the next script.
final class FakeCommandRunner: CommandRunner, @unchecked Sendable {

    enum Script: Sendable {
        /// Emit these events, then finish.
        case events([CommandEvent])
        /// Emit these events, then stay open until the consumer cancels.
        case hangAfter([CommandEvent])
        /// Fail immediately, like a launch error.
        case failure(CommandRunnerError)
    }

    private let lock = NSLock()
    private var scripts: [Script]
    private var _requests: [CommandRequest] = []
    private var _cancellations = 0

    init(_ scripts: [Script]) {
        self.scripts = scripts
    }

    convenience init(_ scripts: Script...) {
        self.init(scripts)
    }

    var requests: [CommandRequest] { lock.withLock { _requests } }
    var cancellations: Int { lock.withLock { _cancellations } }

    func run(_ request: CommandRequest) -> AsyncThrowingStream<CommandEvent, Error> {
        let script: Script = lock.withLock {
            _requests.append(request)
            return scripts.isEmpty ? .events([.exited(0)]) : scripts.removeFirst()
        }
        return AsyncThrowingStream { continuation in
            switch script {
            case .events(let events):
                events.forEach { continuation.yield($0) }
                continuation.finish()
            case .hangAfter(let events):
                events.forEach { continuation.yield($0) }
                continuation.onTermination = { [weak self] termination in
                    if case .cancelled = termination { self?.recordCancellation() }
                }
            case .failure(let error):
                continuation.finish(throwing: error)
            }
        }
    }

    private func recordCancellation() {
        lock.withLock { _cancellations += 1 }
    }
}
