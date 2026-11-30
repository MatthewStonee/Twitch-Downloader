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
