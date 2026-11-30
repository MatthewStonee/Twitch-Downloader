import Foundation

/// A percent update such as `[STATUS] - Downloading 45% [2/4]`.
nonisolated struct ProgressInfo: Equatable, Sendable {
    /// The phase name before the percentage ("Downloading", "Rendering Video").
    var label: String
    var percent: Int
    /// `[step/totalSteps]` when the CLI prints one (videodownload, chatrender's first step).
    var step: Int?
    var totalSteps: Int?
    /// The whole status text, e.g. "Rendering Video 42% (0h0m12s Elapsed | 0h0m9s Remaining)".
    var message: String

    var fraction: Double { Double(min(max(percent, 0), 100)) / 100 }
}

/// One classified line of CLI output.
nonisolated enum CLILine: Equatable, Sendable {
    case progress(ProgressInfo)
    /// A status without a percentage ("Fetching Clip Info", "Fetching Video Info [1/4]").
    case status(String)
    case info(String)
    case warning(String)
    case error(String)
    case verbose(String)
    case ffmpeg(String)
    /// First line of an unhandled .NET exception (process exits 134).
    case crash(String)
    /// `--collision Rename` picked a new name: `'<old>' will be renamed to '<new>'`.
    case renamed(to: String)
    case other(String)
}

/// Classifies TwitchDownloaderCLI output lines. Formats come from the CLI's
/// `CliTaskProgress` and are pinned by real captured output in the test fixtures.
nonisolated enum ProgressParser {

    static func parse(_ rawLine: String) -> CLILine {
        // The CLI pads shorter redraws with trailing spaces.
        let line = rawLine.trimmingCharacters(in: .whitespaces)

        if let message = line.removingPrefix("[STATUS] - ") { return statusLine(message) }
        if let message = line.removingPrefix("[INFO] - ") {
            if let target = renameTarget(message) { return .renamed(to: target) }
            return .info(message)
        }
        if let message = line.removingPrefix("[WARNING] - ") { return .warning(message) }
        if let message = line.removingPrefix("[ERROR] - ") { return .error(message) }
        if let message = line.removingPrefix("[VERBOSE] - ") { return .verbose(message) }
        if let message = line.removingPrefix("<FFMPEG> ") { return .ffmpeg(message) }
        if line.hasPrefix("Unhandled exception.") { return .crash(line) }
        return .other(line)
    }

    private static func statusLine(_ message: String) -> CLILine {
        guard let match = message.firstMatch(of: #/^(?<label>.+?) (?<percent>\d{1,3})%/#),
              let percent = Int(match.output.percent)
        else { return .status(message) }

        var info = ProgressInfo(label: String(match.output.label), percent: percent, message: message)
        if let steps = message.firstMatch(of: #/\[(?<step>\d+)/(?<total>\d+)\]/#) {
            info.step = Int(steps.output.step)
            info.totalSteps = Int(steps.output.total)
        }
        return .progress(info)
    }

    private static func renameTarget(_ message: String) -> String? {
        message.firstMatch(of: #/^'.*' will be renamed to '(?<target>.*)'$/#).map { String($0.output.target) }
    }
}

private extension String {
    nonisolated func removingPrefix(_ prefix: String) -> String? {
        hasPrefix(prefix) ? String(dropFirst(prefix.count)) : nil
    }
}
