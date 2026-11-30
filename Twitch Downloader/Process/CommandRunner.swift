import Foundation

nonisolated struct CommandRequest: Equatable, Sendable {
    var executableURL: URL
    var arguments: [String]
    var workingDirectory: URL?
    /// nil inherits the app's environment.
    var environment: [String: String]?

    /// A copy-pasteable command line for the log panel.
    var displayString: String {
        ([executableURL.path(percentEncoded: false)] + arguments).map { arg in
            arg.contains(where: { $0 == " " || $0 == "'" || $0 == "\"" })
                ? "'" + arg.replacingOccurrences(of: "'", with: "'\\''") + "'"
                : arg
        }.joined(separator: " ")
    }
}

nonisolated enum CommandEvent: Equatable, Sendable {
    case stdout(String)
    case stderr(String)
    /// Always the last event. Signals are reported shell-style as 128 + signal
    /// (a .NET crash aborts with SIGABRT → 134).
    case exited(Int32)
}

nonisolated enum CommandRunnerError: LocalizedError, Equatable {
    case launchFailed(String)

    var errorDescription: String? {
        switch self {
        case .launchFailed(let reason): "Couldn't start TwitchDownloaderCLI: \(reason)"
        }
    }
}

/// Runs an external command and streams its output line by line.
///
/// Cancelling the task that iterates the stream terminates the process (and its
/// children). Swapped for a fake in tests.
nonisolated protocol CommandRunner: Sendable {
    func run(_ request: CommandRequest) -> AsyncThrowingStream<CommandEvent, Error>
}
