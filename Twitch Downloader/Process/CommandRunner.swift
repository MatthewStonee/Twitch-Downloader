import Foundation

nonisolated struct CommandRequest: Equatable, Sendable {
    var executableURL: URL
    var arguments: [String]
    var workingDirectory: URL?
    /// nil inherits the app's environment.
    var environment: [String: String]?
    /// Names the run for `CommandRunner.terminate(_:)`.
    var id = UUID()

    /// A copy-pasteable command line for the log panel.
    var displayString: String {
        ([executableURL.path(percentEncoded: false)] + arguments).map(Self.shellQuoted).joined(separator: " ")
    }

    /// Characters no POSIX shell (sh, bash, zsh) treats specially anywhere in a word.
    private static let shellSafe = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_@%+=:,./-")

    /// Bare if every character is safe; otherwise single-quoted (`'` becomes `'\''`). Quoting
    /// only spaces and quotes missed `&`, `;`, `$`, `#` (a comment in sh), `[` (a zsh glob), ….
    static func shellQuoted(_ argument: String) -> String {
        if !argument.isEmpty, argument.allSatisfy(shellSafe.contains) { return argument }
        return "'" + argument.replacingOccurrences(of: "'", with: "'\\''") + "'"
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
    /// `program` is the executable's file name ("TwitchDownloaderCLI", "ffmpeg").
    case launchFailed(String, program: String = "TwitchDownloaderCLI")

    var errorDescription: String? {
        switch self {
        case .launchFailed(let reason, let program): "Couldn't start \(program): \(reason)"
        }
    }
}

/// Runs an external command and streams its output line by line. Swapped for a fake in tests.
nonisolated protocol CommandRunner: Sendable {
    /// Starts the command. Cancelling the task that iterates the stream also terminates the
    /// process and its children, but the stream then ends at once, while the process may
    /// still be exiting; prefer `terminate(_:)`.
    func run(_ request: CommandRequest) -> AsyncThrowingStream<CommandEvent, Error>

    /// Stops the process tree started for `requestID`: SIGTERM, then SIGKILL after a grace
    /// period. The stream keeps going until the process has really exited (`.exited`), so the
    /// caller can wait for that before cleaning up or starting the next command.
    func terminate(_ requestID: UUID)

    /// For quitting: stops every process tree this runner started and returns once they are
    /// gone, SIGKILLing whatever is still alive after `timeout`. Synchronous on purpose: a
    /// delayed SIGKILL would die with the app.
    func terminateAll(timeout: TimeInterval)
}
