import Foundation

/// How hard the optional "Compress" step squeezes a downloaded VOD: a re-encode to HEVC on the
/// Mac's media engine (`hevc_videotoolbox`) after the download finishes.
///
/// The `-q:v` values were calibrated against the downloaded H.264 with VMAF (100 = identical to
/// the download, so it measures the re-encode alone), on 3-minute samples, on an M1 Pro.
///
/// 1080p30, VOD 436785577 (6 Mbps; a stage presenter and a cinematic trailer), 6× realtime. The
/// first calibration (2026-12-07, other samples of the same VOD) gave the wider ranges:
///
/// | Preset   | `-q:v` | VMAF  | Smaller than the download       |
/// |----------|--------|-------|---------------------------------|
/// | High     | 60     | 93–94 | 43–51% (first calibration 30–67%) |
/// | Balanced | 55     | 91.5  | 56–61% (43–73%)                 |
/// | Small    | 50     | 87    | 70–73% (61–81%)                 |
///
/// 1080p60 (2026-12-08; 6–7 Mbps), 3.1× realtime. Worlds 2024 final, VOD 2292032683: busy
/// gameplay and a near-static graphic. GDQ Flame Fatales 2025, VOD 2569041159: a rhythm-game run.
///
/// | Preset   | VMAF      | Size against the download                          |
/// |----------|-----------|----------------------------------------------------|
/// | High     | 90–92.5   | calm: 40% smaller; busy: 25–39% *bigger*           |
/// | Balanced | 87–91     | calm: 51% smaller; busy: 5–11% *bigger*            |
/// | Small    | 81.5–87.5 | calm: 65% smaller; busy: 22–24% smaller            |
///
/// 720p60 (2026-12-09; the same three scenes, which Twitch gives 3.0–3.2 Mbps), 5.2× realtime:
///
/// | Preset   | VMAF    | Size against the download                  |
/// |----------|---------|--------------------------------------------|
/// | High     | 89–92   | calm: 28% smaller; busy: 34% *bigger*      |
/// | Balanced | 86–90   | calm: 39% smaller; busy: 11–14% *bigger*   |
/// | Small    | 80–86.5 | calm: 54% smaller; busy: 13–20% smaller    |
///
/// Constant quality spends bits per frame, so 60 fps costs about twice the bits per second at
/// the same `-q:v`, while Twitch's bitrate barely grows with the frame rate. Busy 1080p60 needs
/// a file bigger than the download to reach VMAF 90 (q70: 2.5×). When the encode isn't smaller,
/// the queue keeps the download. Values that meet the ~95/93/90 targets at 30 fps (65/60/54)
/// would leave no preset that shrinks busy 60 fps footage, so the presets stay: they're 1.5–3
/// VMAF points under the targets, well under one just-noticeable difference (about 6).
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

    /// The measured range of savings at 1080p30, for the VOD tab's caption.
    var typicalSavings: String {
        switch self {
        case .high: "30–67%"
        case .balanced: "43–73%"
        case .small: "61–81%"
        }
    }

    /// How much calm 60 fps footage saves at 1080p60, or at 720p60 (Twitch gives it less than half
    /// the bitrate, so there's less to save). Busy footage: see `warns(for:)`.
    private func calmSixtyFPSSavings(at720p: Bool) -> String {
        switch self {
        case .high: at720p ? "30%" : "40%"
        case .balanced: at720p ? "40%" : "50%"
        case .small: at720p ? "55%" : "65%"
        }
    }

    /// Whether busy footage of `stream` (a quality name such as "1080p60") probably comes out
    /// bigger than the download, so the queue would keep the download after a long encode: any
    /// frame rate above 30 at High or Balanced. False while the stream isn't known.
    func warns(for stream: String?) -> Bool {
        guard self != .small, let fps = stream.flatMap(QualityChoice.frameRate(of:)) else { return false }
        return fps > 30
    }

    /// The VOD tab's caption for `stream`, the quality about to be downloaded ("1080p60", or nil
    /// until Get Info lists it): the savings and encode time measured at its frame rate, or at
    /// both frame rates while it isn't known. No-break spaces keep numbers with their units.
    func caption(for stream: String?) -> String {
        guard let stream, let fps = QualityChoice.frameRate(of: stream) else {
            return "\(label) is usually \(typicalSavings) smaller than Twitch's 1080p30 file. At 1080p60, calm "
                + "scenes come out about \(calmSixtyFPSSavings(at720p: false)) smaller, but busy gameplay "
                + (self == .small ? "only about 20%, with softer detail. " : "comes out bigger, so the download is kept. ")
                + "It takes about 10\u{00A0}min per hour of 1080p30 video and 20\u{00A0}min for 1080p60 "
                + "(on an M1\u{00A0}Pro)."
        }
        guard fps > 30 else {
            return "\(label) is usually \(typicalSavings) smaller than Twitch's 1080p30 file. It takes about "
                + "10\u{00A0}min per hour of video (1080p30 on an M1\u{00A0}Pro)."
        }
        // Measured at 1080p60 (3.1× realtime) and 720p60 (5.2×): a lower 60 fps quality is closest
        // to 720p60, a higher one to 1080p60. The text names the format the figures come from.
        let at720p = (QualityChoice.height(of: stream) ?? 1080) <= 720
        let measured = "\(at720p ? 12 : 20)\u{00A0}min of encoding per hour of video "
            + "(\(at720p ? "720p60" : "1080p60") on an M1\u{00A0}Pro)"
        let calm = calmSixtyFPSSavings(at720p: at720p)
        if self == .small {
            return "This quality is \(fps)\u{00A0}fps. Small makes busy gameplay about \(at720p ? "15%" : "20%") "
                + "smaller, with visibly softer detail, and calm scenes about \(calm) smaller. It takes about "
                + "\(measured)."
        }
        return "This quality is \(fps)\u{00A0}fps. Busy gameplay usually comes out bigger at \(label), so the "
            + "download is kept as it is, after about \(measured). Calm scenes come out about \(calm) smaller. "
            + "For mostly gameplay, choose Small or turn off Compress."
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
