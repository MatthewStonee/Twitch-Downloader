import Foundation
import Observation

/// One queued CLI run and everything the UI shows about it.
@Observable
final class DownloadJob: Identifiable {

    enum Status: Equatable {
        case queued, running, done, failed(String), cancelled

        var isFinished: Bool {
            switch self {
            case .done, .failed, .cancelled: true
            case .queued, .running: false
            }
        }
    }

    struct LogLine: Identifiable, Equatable {
        let id: Int
        var text: String
        var isError: Bool
    }

    static let maxLogLines = 5_000

    let id = UUID()
    let title: String
    let options: JobOptions
    /// Where the file goes: the path from the form while the job runs; once it ends, the real
    /// file (a Keep Both rename like " (1)" included) or, after a failure, the kept
    /// "(incomplete)" file. The CLI itself writes to a staging file (see `JobQueue`).
    var outputURL: URL
    /// The file the CLI says it wrote instead of the one it was given
    /// (`'<old>' will be renamed to '<new>'`).
    @ObservationIgnored private(set) var cliRenamedOutput: URL?
    private(set) var finishedAt: Date?
    private(set) var status: Status = .queued {
        didSet { if status.isFinished { finishedAt = Date() } }
    }
    private(set) var progressPhase: String?
    /// 0...1, or nil while the current phase has no percentage.
    private(set) var progress: Double?
    private(set) var statusText = "Queued"
    private(set) var log: [LogLine] = []
    private(set) var exitCode: Int32?
    /// The exact command that ran, shell-quoted (for "Copy Command").
    private(set) var commandLine: String?
    @ObservationIgnored var cancelRequested = false

    @ObservationIgnored private var lastError: String?
    @ObservationIgnored private var crashLine: String?
    @ObservationIgnored private var nextLogID = 0
    /// Label of the progress line at the end of the log, so `\r` redraws replace it
    /// instead of adding hundreds of lines.
    @ObservationIgnored private var trailingProgressLabel: String?

    init(title: String, options: JobOptions) {
        self.title = title
        self.options = options
        self.outputURL = options.outputURL
    }

    var logText: String { log.map(\.text).joined(separator: "\n") }

    // MARK: State changes

    func markRunning() {
        status = .running
        statusText = "Starting…"
        progress = nil
    }

    /// Cancel was requested; the CLI is being stopped (up to the runner's grace period).
    func markStopping() {
        statusText = "Cancelling…"
        progress = nil
    }

    func markCancelled() {
        status = .cancelled
        statusText = "Cancelled"
        appendLog("Cancelled by user.", isError: false)
    }

    /// - Parameter exitCode: the CLI's exit code, when it exited but the job still failed
    ///   (e.g. 0 with no output file).
    func markFailed(_ message: String, exitCode: Int32? = nil) {
        if let exitCode { self.exitCode = exitCode }
        status = .failed(message)
        statusText = message
        appendLog(message, isError: true)
    }

    /// Final state from the exit code. 0 is success; otherwise the most useful message wins.
    func finish(exitCode: Int32?) {
        self.exitCode = exitCode
        guard let exitCode else {
            markFailed("TwitchDownloaderCLI stopped without reporting an exit code.")
            return
        }
        if exitCode == 0 {
            status = .done
            progress = 1
            statusText = "Done"
            return
        }
        markFailed(failureMessage(exitCode: exitCode))
    }

    func failureMessage(exitCode: Int32) -> String {
        if let lastError { return lastError }
        if let crashLine {
            let detail = crashLine.replacingOccurrences(of: "Unhandled exception. ", with: "")
            return "TwitchDownloaderCLI crashed (\(detail)). This usually means the video no longer exists or is private."
        }
        return "TwitchDownloaderCLI exited with code \(exitCode)."
    }

    // MARK: Output

    /// An app-side message in the log (not CLI output).
    func note(_ text: String) {
        appendLog(text, isError: false)
    }

    func recordCommand(_ request: CommandRequest) {
        commandLine = request.displayString
        appendLog("$ " + request.displayString, isError: false)
    }

    func handle(_ line: String, isStderr: Bool) {
        let text = line.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return }

        let parsed = ProgressParser.parse(text)
        switch parsed {
        case .progress(let info):
            progressPhase = info.label
            progress = info.fraction
            statusText = info.message
            if trailingProgressLabel == info.label, !log.isEmpty {
                log[log.count - 1].text = text
            } else {
                appendLog(text, isError: false)
                trailingProgressLabel = info.label
            }
            return
        case .status(let message):
            progressPhase = nil
            statusText = message
            progress = nil
        case .error(let message):
            lastError = message
        case .crash(let firstLine):
            if crashLine == nil { crashLine = firstLine }
        case .renamed(let path):
            cliRenamedOutput = URL(fileURLWithPath: path)
        case .info, .warning, .verbose, .ffmpeg, .other:
            break
        }

        let isError: Bool = switch parsed {
        case .error, .crash: true
        default: isStderr
        }
        appendLog(text, isError: isError)
    }

    private func appendLog(_ text: String, isError: Bool) {
        trailingProgressLabel = nil
        log.append(LogLine(id: nextLogID, text: text, isError: isError))
        nextLogID += 1
        if log.count > Self.maxLogLines {
            log.removeFirst(log.count - Self.maxLogLines)
        }
    }
}
