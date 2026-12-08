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
    /// A cancel is under way: the CLI (or ffmpeg) was asked to stop and hasn't exited yet.
    private(set) var isStopping = false
    /// True while ffmpeg compresses the finished download (the VOD tab's Compress option).
    private(set) var isCompressing = false
    /// How much smaller the compressed file is, once it has replaced the original.
    private(set) var compressionResult: CompressionResult?
    /// Why a job with Compress on kept the uncompressed download ("Not compressed: cancelled").
    private(set) var compressionNote: String?

    @ObservationIgnored private var lastError: String?
    @ObservationIgnored private var crashLine: String?
    /// The last ffmpeg stderr line that looked like an error, for the failure message.
    @ObservationIgnored private(set) var lastFFmpegError: String?
    @ObservationIgnored private var ffmpegProgress = FFmpegProgressParser()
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

    /// The activity strip's short status while running: the phase ("Compressing"), else the
    /// status line ("Stopping compression…").
    var activityText: String { progressPhase ?? statusText }

    // MARK: State changes

    func markRunning() {
        status = .running
        statusText = "Starting…"
        progress = nil
    }

    /// Cancel was requested; the CLI (or ffmpeg) is being stopped (up to the runner's grace period).
    func markStopping() {
        isStopping = true
        statusText = isCompressing ? "Stopping compression…" : "Cancelling…"
        progressPhase = nil
        progress = nil
    }

    /// The download finished; ffmpeg now compresses it.
    func beginCompressing() {
        isCompressing = true
        ffmpegProgress = FFmpegProgressParser()
        lastFFmpegError = nil
        progressPhase = FFmpegProgressUpdate.label
        progress = nil
        statusText = "\(FFmpegProgressUpdate.label)…"
    }

    /// ffmpeg is done (or stopped); which file is kept is settled afterwards.
    func endCompressing() {
        isCompressing = false
        progressPhase = nil
    }

    /// - Parameters:
    ///   - result: set once the compressed file is in place and the download deleted.
    ///   - note: why the download was kept as it was, when it was.
    func recordCompression(result: CompressionResult?, note: String?) {
        compressionResult = result
        compressionNote = note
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
            updateProgress(label: info.label, fraction: info.fraction, message: info.message, logText: text)
            return
        case .status(let message) where !isStopping:
            progressPhase = nil
            statusText = message
            progress = nil
        case .status:
            break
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

    /// ffmpeg output during the compress step. stdout is `-progress` (one log line per phase,
    /// redrawn in place like the CLI's); stderr is ffmpeg's log, shown red only for errors.
    func handleFFmpeg(_ line: String, isStderr: Bool) {
        let text = line.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return }
        guard isStderr else {
            if let update = ffmpegProgress.consumeStdout(text) {
                updateProgress(label: FFmpegProgressUpdate.label, fraction: update.fraction,
                               message: update.message, logText: update.message)
            }
            return
        }
        ffmpegProgress.consumeStderr(text)
        let isError = FFmpegProgressParser.isErrorLine(text)
        if isError { lastFFmpegError = text }
        appendLog(text, isError: isError)
    }

    /// A percent update: the phase's single log line is redrawn in place, so `\r` redraws (or
    /// ffmpeg's twice-a-second reports) don't add hundreds of lines.
    ///
    /// While stopping, output still reaches the log (it's how ffmpeg reports finishing its file
    /// after SIGTERM), but the visible state stays "Stopping…" until the process has exited.
    private func updateProgress(label: String, fraction: Double?, message: String, logText: String) {
        if !isStopping {
            progressPhase = label
            progress = fraction
            statusText = message
        }
        if trailingProgressLabel == label, !log.isEmpty {
            log[log.count - 1].text = logText
        } else {
            appendLog(logText, isError: false)
            trailingProgressLabel = label
        }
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
