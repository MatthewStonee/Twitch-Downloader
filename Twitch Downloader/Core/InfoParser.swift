import Foundation

/// One entry in the quality picker.
nonisolated struct QualityOption: Hashable, Identifiable, Sendable {
    /// Passed to `--quality`, e.g. "1080p30" (VOD) or "720p" (clip).
    var name: String
    /// Shown in the picker, e.g. "1080p30 (Source)".
    var label: String
    var isAudioOnly = false

    var id: String { name }
    var choice: QualityChoice { isAudioOnly ? .audioOnly : .named(name) }
}

extension QualityChoice {

    /// The quality to select once Get Info has listed what the media offers.
    ///
    /// - A named quality the media offers stays (matched exactly, else by height).
    /// - A named quality it doesn't offer (left over from the previous VOD, or a default it
    ///   lacks) becomes the default as the media offers it, else Best. The CLI would otherwise
    ///   fall back to Best silently while the picker still showed the old name.
    /// - Best, Worst and Audio only stay; except that clip drafts start on Best when the
    ///   default is a named quality (clips list heights only after Get Info), so a clip's Best
    ///   takes the default now.
    static func reconciled(_ current: QualityChoice, options: [QualityOption],
                           default defaultChoice: QualityChoice, isClip: Bool) -> QualityChoice {
        let fallback: QualityChoice = switch defaultChoice {
        case .named: matching(defaultChoice, in: options) ?? .best
        case .audioOnly where isClip: .best
        default: defaultChoice
        }
        switch current {
        case .named: return matching(current, in: options) ?? fallback
        case .best where isClip: return fallback
        default: return current
        }
    }

    /// `choice` as the media lists it: the exact name, else the first video quality with the
    /// same height ("720p60" → "720p30"; clip names drop the frame rate when Twitch reports 0).
    static func matching(_ choice: QualityChoice, in options: [QualityOption]) -> QualityChoice? {
        guard case .named(let name) = choice else { return nil }
        if let exact = options.first(where: { $0.name == name }) { return exact.choice }
        guard let height = height(of: name) else { return nil }
        return options.first { !$0.isAudioOnly && Self.height(of: $0.name) == height }?.choice
    }

    /// 720 for "720p60" or "720p".
    nonisolated static func height(of name: String) -> Int? {
        name.firstMatch(of: /^(\d+)p/).flatMap { Int($0.1) }
    }

    /// The name of the video stream this choice downloads, from the qualities Get Info listed:
    /// Best is the first (Twitch lists the source first) and Worst the last, which is what the
    /// CLI picks (verified 2026-12-09: `best` 1080p60 source, `worst` 160p30). Nil until Get Info
    /// lists it: before that even a name isn't certain, because the CLI falls back from a name
    /// it can't find to the same height ("1080p60" downloads 1080p30 from a 30 fps VOD).
    func streamName(in options: [QualityOption]) -> String? {
        let videos = options.filter { !$0.isAudioOnly }
        return switch self {
        case .named(let name): videos.contains { $0.name == name } ? name : nil
        case .best: videos.first?.name
        case .worst: videos.last?.name
        case .audioOnly: nil
        }
    }

    /// 60 for "1080p60"; nil for a name without a frame rate ("1080p").
    nonisolated static func frameRate(of name: String) -> Int? {
        name.wholeMatch(of: /\d+p(\d+)/).flatMap { Int($0.1) }
    }
}

/// What "Get Info" learns about a VOD or clip.
nonisolated struct MediaInfo: Equatable, Sendable {
    var title: String
    var channel: String?
    var durationSeconds: Double?
    var qualities: [QualityOption]
}

nonisolated enum InfoParserError: LocalizedError, Equatable {
    case notFound(String)
    case malformed

    var errorDescription: String? {
        switch self {
        case .notFound(let what): "\(what) not found. It may be deleted, expired or private."
        case .malformed: "Couldn't read the video info returned by TwitchDownloaderCLI."
        }
    }
}

/// Parses `TwitchDownloaderCLI info --format Raw` output.
///
/// - Clip: a single GQL JSON object; qualities are in `data.clip.assets[0].videoQualities`.
/// - VOD: the video GQL JSON on line 1, chapters JSON on line 2, then the HLS master
///   playlist. Qualities come from the playlist's `#EXT-X-MEDIA` / `#EXT-X-STREAM-INF` pairs.
nonisolated enum InfoParser {

    static func parse(_ output: String, for id: TwitchID) throws -> MediaInfo {
        switch id {
        case .vod: try parseVOD(output)
        case .clip: try parseClip(output)
        }
    }

    // MARK: Clip

    static func parseClip(_ output: String) throws -> MediaInfo {
        guard let json = firstJSONLine(in: output) else { throw InfoParserError.malformed }
        let response: ClipResponse
        do { response = try JSONDecoder().decode(ClipResponse.self, from: Data(json.utf8)) }
        catch { throw InfoParserError.malformed }
        guard let clip = response.data.clip else { throw InfoParserError.notFound("Clip") }

        let source = clip.assets?.first?.videoQualities ?? clip.videoQualities ?? []
        let qualities = source.map { q -> QualityOption in
            let fps = Int((q.frameRate ?? 0).rounded())
            let name = fps > 0 ? "\(q.quality)p\(fps)" : "\(q.quality)p"
            return QualityOption(name: name, label: name)
        }
        return MediaInfo(
            title: clip.title.trimmingCharacters(in: .whitespaces),
            channel: clip.broadcaster?.displayName,
            durationSeconds: clip.durationSeconds,
            qualities: qualities
        )
    }

    // MARK: VOD

    static func parseVOD(_ output: String) throws -> MediaInfo {
        guard let json = firstJSONLine(in: output) else { throw InfoParserError.malformed }
        let response: VideoResponse
        do { response = try JSONDecoder().decode(VideoResponse.self, from: Data(json.utf8)) }
        catch { throw InfoParserError.malformed }
        guard let video = response.data.video else { throw InfoParserError.notFound("VOD") }

        return MediaInfo(
            title: video.title ?? "Untitled VOD",
            channel: video.owner?.displayName,
            durationSeconds: video.lengthSeconds,
            qualities: playlistQualities(output)
        )
    }

    /// Reads `#EXT-X-MEDIA` (group/name) followed by `#EXT-X-STREAM-INF` (resolution, fps).
    /// Names mirror the CLI's own: `{height}p{fps rounded}`, so `--quality` matches exactly.
    static func playlistQualities(_ playlist: String) -> [QualityOption] {
        var options: [QualityOption] = []
        var pendingGroup: String?
        var pendingName: String?

        for rawLine in playlist.split(whereSeparator: \.isNewline) {
            let line = String(rawLine)
            if line.hasPrefix("#EXT-X-MEDIA:") {
                let attrs = attributes(line)
                pendingGroup = attrs["GROUP-ID"]
                pendingName = attrs["NAME"]
            } else if line.hasPrefix("#EXT-X-STREAM-INF:") {
                let attrs = attributes(line)
                let group = pendingGroup ?? attrs["VIDEO"] ?? ""
                if group == "audio_only" {
                    options.append(QualityOption(name: "audio", label: "Audio only", isAudioOnly: true))
                } else {
                    let height = attrs["RESOLUTION"]?.split(separator: "x").last.flatMap { Int($0) }
                    let fps = attrs["FRAME-RATE"].flatMap(Double.init).map { Int($0.rounded()) }
                    let name: String
                    if let height {
                        name = fps.map { "\(height)p\($0)" } ?? "\(height)p"
                    } else {
                        name = pendingName ?? group
                    }
                    let label = group == "chunked" ? "\(name) (Source)" : name
                    if !name.isEmpty, !options.contains(where: { $0.name == name }) {
                        options.append(QualityOption(name: name, label: label))
                    }
                }
                pendingGroup = nil
                pendingName = nil
            }
        }
        // Video qualities first (highest first, as Twitch lists them), audio last.
        return options.filter { !$0.isAudioOnly } + options.filter(\.isAudioOnly)
    }

    /// Parses `KEY=VALUE,KEY="quoted, value"` attribute lists.
    static func attributes(_ line: String) -> [String: String] {
        guard let colon = line.firstIndex(of: ":") else { return [:] }
        var result: [String: String] = [:]
        var key = "", value = "", readingKey = true, inQuotes = false
        func commit() {
            if !key.isEmpty { result[key] = value }
            key = ""; value = ""; readingKey = true
        }
        for ch in line[line.index(after: colon)...] {
            switch ch {
            case "\"": inQuotes.toggle()
            case "=" where readingKey && !inQuotes: readingKey = false
            case "," where !inQuotes: commit()
            default: if readingKey { key.append(ch) } else { value.append(ch) }
            }
        }
        commit()
        return result
    }

    private static func firstJSONLine(in output: String) -> String? {
        output.split(whereSeparator: \.isNewline).first { $0.hasPrefix("{") }.map(String.init)
    }

    // MARK: JSON shapes (only the fields we use)

    private struct ClipResponse: Decodable {
        struct DataField: Decodable { let clip: Clip? }
        struct Clip: Decodable {
            let title: String
            let durationSeconds: Double?
            let broadcaster: Person?
            let assets: [Asset]?
            let videoQualities: [VideoQuality]?
        }
        struct Asset: Decodable { let videoQualities: [VideoQuality]? }
        struct VideoQuality: Decodable {
            let quality: String
            let frameRate: Double?
        }
        let data: DataField
    }

    private struct VideoResponse: Decodable {
        struct DataField: Decodable { let video: Video? }
        struct Video: Decodable {
            let title: String?
            let lengthSeconds: Double?
            let owner: Person?
        }
        let data: DataField
    }

    private struct Person: Decodable { let displayName: String? }
}
