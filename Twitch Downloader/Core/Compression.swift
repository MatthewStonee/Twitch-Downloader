import Foundation

/// How hard the optional "Compress" step squeezes a downloaded VOD: a re-encode to HEVC on the
/// Mac's media engine (`hevc_videotoolbox`) after the download finishes.
///
/// The `-q:v` values were calibrated on 1080p samples of VOD 436785577 against the downloaded
/// H.264 source (6 Mbps) with VMAF (100 = identical to the source):
///
/// | Preset   | `-q:v` | VMAF | Smaller than the download                     |
/// |----------|--------|------|-----------------------------------------------|
/// | High     | 60     | ~94  | 30% (busy game trailers) – 67% (stage, talk)  |
/// | Balanced | 55     | ~92  | 43% – 73%                                     |
/// | Small    | 50     | ~88  | 61% – 81%                                     |
///
/// The VMAF score stays put across content; the saving depends on how busy the picture is.
/// Above ~65 the HEVC file can come out *bigger* than Twitch's H.264 (q70: +27%), which is
/// why the queue keeps the original when the encode isn't smaller.
nonisolated enum CompressionQuality: String, CaseIterable, Identifiable, Codable, Sendable {
    case high, balanced, small

    var id: String { rawValue }

    var label: String {
        switch self {
        case .high: "High"
        case .balanced: "Balanced"
        case .small: "Small"
        }
    }

    /// `-q:v` for `hevc_videotoolbox`: 1–100, higher is better quality and a bigger file.
    var videoToolboxQuality: Int {
        switch self {
        case .high: 60
        case .balanced: 55
        case .small: 50
        }
    }

    /// The measured range of savings, for the VOD tab's caption.
    var typicalSavings: String {
        switch self {
        case .high: "30–67%"
        case .balanced: "43–73%"
        case .small: "61–81%"
        }
    }
}

/// How much a compressed VOD saved. Stored on the job and in history, because the original is
/// deleted once the compressed file replaces it and can't be measured afterwards.
nonisolated struct CompressionResult: Codable, Equatable, Sendable {
    var originalBytes: Int64
    var compressedBytes: Int64

    /// 0.61 for a file 61% smaller than the original.
    var savedFraction: Double {
        guard originalBytes > 0 else { return 0 }
        return 1 - Double(compressedBytes) / Double(originalBytes)
    }

    /// 61 for a file 61.7% smaller: whole percent, rounded down, so a file is never called 100%
    /// smaller. Worked out on the byte counts themselves, not `savedFraction`: in floating point,
    /// 1 − 900/1000 is 0.0999…, which rounded an exact 10% down to 9%. The 128-bit product
    /// can't overflow, whatever the sizes.
    var savedPercent: Int {
        guard originalBytes > 0, compressedBytes < originalBytes else { return 0 }
        let saved = originalBytes - max(compressedBytes, 0)
        return Int(originalBytes.dividingFullWidth(saved.multipliedFullWidth(by: 100)).quotient)
    }

    /// "61%". A real but tiny saving reads "<1%" rather than "0%".
    var savedPercentText: String {
        let percent = savedPercent
        if percent == 0 { return originalBytes > 0 && compressedBytes < originalBytes ? "<1%" : "0%" }
        return "\(percent)%"
    }

    /// "61% smaller".
    var shortSummary: String { "\(savedPercentText) smaller" }

    /// "Compressed to 2.4 GB from 6.2 GB (61% smaller)". Sizes in Finder's units (1 GB = 10⁹ bytes).
    var summary: String { summary(locale: .current) }

    func summary(locale: Locale) -> String {
        let style = ByteCountFormatStyle(style: .file, locale: locale)
        return "Compressed to \(style.format(compressedBytes)) from \(style.format(originalBytes)) (\(shortSummary))"
    }
}

/// ffmpeg arguments for the compress step. Pure: no I/O, no globals.
nonisolated enum FFmpegArgumentBuilder {

    /// Re-encodes the video to HEVC on the media engine and copies the audio.
    ///
    /// - `-nostdin -y`: the app's stdin is `/dev/null`; without `-y`, ffmpeg then refuses any
    ///   existing output (even `/dev/null`). The output is a job-owned staging name.
    /// - `-loglevel info -nostats`: the input dump on stderr carries `Duration:`, which turns
    ///   `-progress`'s `out_time_us` into a percentage; `-nostats` drops the `\r` stats line.
    /// - `-progress pipe:1`: `key=value` blocks on stdout, see `FFmpegProgressParser`.
    /// - `-map 0:v:0 -map 0:a?`: the video and any audio. The CLI's chapter text track is
    ///   rebuilt by the mp4 muxer from the chapters, which ffmpeg copies by default.
    /// - `-tag:v hvc1`: QuickTime and Quick Look only play HEVC tagged `hvc1`, not ffmpeg's
    ///   default `hev1`.
    /// - No `-movflags +faststart`: it rewrites the whole file once more at the end, with no
    ///   progress, and a local file doesn't need it.
    static func compress(input: URL, output: URL, quality: CompressionQuality) -> [String] {
        [
            "-hide_banner", "-nostdin", "-nostats", "-loglevel", "info", "-progress", "pipe:1", "-y",
            "-hwaccel", "videotoolbox",
            "-i", path(input),
            "-map", "0:v:0", "-map", "0:a?", "-map_metadata", "0",
            "-c:v", "hevc_videotoolbox", "-q:v", String(quality.videoToolboxQuality), "-tag:v", "hvc1",
            "-c:a", "copy",
            path(output),
        ]
    }

    private static func path(_ url: URL) -> String {
        url.path(percentEncoded: false)
    }
}

/// One `-progress` report from ffmpeg.
nonisolated struct FFmpegProgressUpdate: Equatable, Sendable {
    /// 0...1, or nil while the input's duration or the output time is unknown.
    var fraction: Double?
    /// Encoding speed relative to realtime (6.1 = six times faster than playback).
    var speed: Double?
    /// `progress=end`. ffmpeg also prints it when stopped by SIGTERM (it then exits 255), so
    /// only the exit code says whether the encode finished.
    var isEnd: Bool
    /// "Compressing 45% (6.1×, about 2 min left)".
    var message: String

    static let label = "Compressing"
}

/// Turns ffmpeg's output into progress for the compress step.
///
/// stderr (at `-loglevel info`) dumps the input, including `Duration: 00:03:00.01, …`. stdout
/// (`-progress pipe:1`) repeats blocks of `key=value` lines, each ending in
/// `progress=continue` or `progress=end`:
///
///     out_time_us=4000000
///     speed=6.1x
///     progress=continue
nonisolated struct FFmpegProgressParser: Sendable {
    /// The input's length, from the first `Duration:` line.
    private(set) var durationSeconds: Double?
    private var outTimeSeconds: Double?
    private var speed: Double?

    /// Feeds one stderr line; picks up the input's duration.
    mutating func consumeStderr(_ line: String) {
        guard durationSeconds == nil, let duration = Self.duration(in: line) else { return }
        durationSeconds = duration
    }

    /// Feeds one stdout line; returns an update when a block ends.
    mutating func consumeStdout(_ rawLine: String) -> FFmpegProgressUpdate? {
        let line = rawLine.trimmingCharacters(in: .whitespaces)
        guard let equals = line.firstIndex(of: "=") else { return nil }
        let key = line[..<equals]
        let value = String(line[line.index(after: equals)...])
        switch key {
        case "out_time_us":
            // "N/A" before the first frame is written.
            if let micros = Double(value), micros >= 0 { outTimeSeconds = micros / 1_000_000 }
        case "speed":
            speed = Double(value.replacingOccurrences(of: "x", with: "").trimmingCharacters(in: .whitespaces))
                .flatMap { $0 > 0 ? $0 : nil }
        case "progress":
            return update(isEnd: value == "end")
        default:
            break
        }
        return nil
    }

    private func update(isEnd: Bool) -> FFmpegProgressUpdate {
        var fraction: Double?
        if let durationSeconds, durationSeconds > 0, let outTimeSeconds {
            fraction = min(max(outTimeSeconds / durationSeconds, 0), 1)
        }
        var remaining: Double?
        if let durationSeconds, let outTimeSeconds, let speed {
            remaining = max(durationSeconds - outTimeSeconds, 0) / speed
        }
        var details: [String] = []
        if let speed { details.append(String(format: "%.1f×", speed)) }
        if let remaining, !isEnd { details.append(Self.remainingText(remaining)) }
        var message = FFmpegProgressUpdate.label
        if let fraction { message += " \(Int((fraction * 100).rounded(.down)))%" }
        if !details.isEmpty { message += " (\(details.joined(separator: ", ")))" }
        return FFmpegProgressUpdate(fraction: fraction, speed: speed, isEnd: isEnd, message: message)
    }

    /// The seconds in ffmpeg's input duration line, `  Duration: HH:MM:SS.ss, start: …`, or nil
    /// (also for `Duration: N/A`). Only a line that *starts* with it counts: the input dump also
    /// shows the file name and the VOD's title and description, which can contain the same words
    /// (`title : Duration: 00:01:00`) and would otherwise set the length.
    static func duration(in line: String) -> Double? {
        guard let match = line.prefixMatch(of: #/\s*Duration: (?<h>\d+):(?<m>\d{2}):(?<s>\d{2}(?:\.\d+)?)(?:,|$)/#),
              let h = Double(match.output.h), let m = Double(match.output.m), let s = Double(match.output.s)
        else { return nil }
        return h * 3600 + m * 60 + s
    }

    /// "less than a minute left", "about 12 min left", "about 1 h 5 min left".
    static func remainingText(_ seconds: Double) -> String {
        guard seconds >= 60 else { return "less than a minute left" }
        let minutes = Int((seconds / 60).rounded())
        guard minutes >= 60 else { return "about \(minutes) min left" }
        let rest = minutes % 60
        return rest == 0 ? "about \(minutes / 60) h left" : "about \(minutes / 60) h \(rest) min left"
    }

    /// ffmpeg's stderr mixes the input dump with problems; these are the lines worth showing red
    /// and quoting when the encode fails ("Unknown encoder 'x'", "Error opening input file …").
    /// Metadata lines (`title           : Error 404 any%`, and their `: …` continuations) carry the
    /// VOD's own text, so they never count.
    static func isErrorLine(_ line: String) -> Bool {
        if line.firstMatch(of: #/^\s*(?:[A-Za-z_]+\s*)?: /#) != nil { return false }
        let lower = line.lowercased()
        return lower.contains("error") || lower.hasPrefix("unknown encoder") || lower.contains("invalid argument")
            || lower.contains("no such file") || lower.contains("permission denied")
            || lower.contains("cannot create compression session")
    }
}
