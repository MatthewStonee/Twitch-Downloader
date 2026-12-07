import Foundation

/// What to do when the output file already exists. Always passed to the CLI as
/// `--collision`, because the CLI's default (`Prompt`) blocks on stdin.
nonisolated enum CollisionPolicy: String, CaseIterable, Identifiable, Sendable {
    case rename = "Rename"
    case overwrite = "Overwrite"

    var id: String { rawValue }
    var cliValue: String { rawValue }
}

/// A quality the user picked. `named` values come from `info` (e.g. "1080p60", "720p").
nonisolated enum QualityChoice: Hashable, Codable, Sendable {
    case best
    case worst
    case audioOnly
    case named(String)

    /// The value for `-q/--quality`, or nil to omit the flag (the CLI then picks the best).
    var cliValue: String? {
        switch self {
        case .best: nil
        case .worst: "worst"
        case .audioOnly: "audio"
        case .named(let name): name
        }
    }

    var label: String {
        switch self {
        case .best: "Best"
        case .worst: "Worst"
        case .audioOnly: "Audio only"
        case .named(let name): name
        }
    }

    /// Restores a choice saved in settings ("Best", "Worst", "Audio only" or a name).
    init(storedValue: String) {
        switch storedValue {
        case "", QualityChoice.best.label: self = .best
        case QualityChoice.worst.label: self = .worst
        case QualityChoice.audioOnly.label: self = .audioOnly
        default: self = .named(storedValue)
        }
    }
}

nonisolated struct VideoDownloadOptions: Equatable, Codable, Sendable {
    var videoID: String
    var outputURL: URL
    var quality: QualityChoice = .best
    /// Seconds from the start of the VOD.
    var trimStart: Double?
    var trimEnd: Double?
    /// Re-encode to HEVC after downloading (see `CompressionQuality`); nil keeps Twitch's file.
    /// Optional so history written before compression existed still decodes.
    var compression: CompressionQuality?
}

nonisolated struct ClipDownloadOptions: Equatable, Codable, Sendable {
    var clipSlug: String
    var outputURL: URL
    var quality: QualityChoice = .best
}

nonisolated enum ChatFormat: String, CaseIterable, Identifiable, Codable, Sendable {
    case json, html, txt

    var id: String { rawValue }
    var fileExtension: String { rawValue }
    var label: String {
        switch self {
        case .json: "JSON"
        case .html: "HTML"
        case .txt: "Text"
        }
    }
}

nonisolated struct ChatDownloadOptions: Equatable, Codable, Sendable {
    /// A VOD id or a clip slug; the CLI accepts either.
    var id: String
    /// The output extension decides the format (.json/.html/.txt).
    var outputURL: URL
    var trimStart: Double?
    var trimEnd: Double?
    var embedImages: Bool = false
}

nonisolated struct ChatRenderOptions: Equatable, Codable, Sendable {
    var inputURL: URL
    var outputURL: URL
    var width: Int = 350
    var height: Int = 600
    var framerate: Int = 30
    var fontSize: Int = 12
    /// `#RRGGBB` or `#AARRGGBB`.
    var backgroundColor: String = "#111111"
}

/// Everything a queued job needs to build its command line. `Codable` so download
/// history can store it and "Download Again" can re-queue the exact same job; the
/// synthesized format is pinned by a v1 sample in `HistoryTests`.
nonisolated enum JobOptions: Equatable, Codable, Sendable {
    case video(VideoDownloadOptions)
    case clip(ClipDownloadOptions)
    case chatDownload(ChatDownloadOptions)
    case chatRender(ChatRenderOptions)

    var outputURL: URL {
        switch self {
        case .video(let o): o.outputURL
        case .clip(let o): o.outputURL
        case .chatDownload(let o): o.outputURL
        case .chatRender(let o): o.outputURL
        }
    }

    func withOutputURL(_ url: URL) -> JobOptions {
        switch self {
        case .video(var o): o.outputURL = url; return .video(o)
        case .clip(var o): o.outputURL = url; return .clip(o)
        case .chatDownload(var o): o.outputURL = url; return .chatDownload(o)
        case .chatRender(var o): o.outputURL = url; return .chatRender(o)
        }
    }

    /// Verbs that shell out to ffmpeg get an explicit `--ffmpeg-path`.
    var needsFFmpeg: Bool {
        switch self {
        case .video, .clip, .chatRender: true
        case .chatDownload: false
        }
    }

    var kindName: String {
        switch self {
        case .video: "VOD"
        case .clip: "Clip"
        case .chatDownload: "Chat"
        case .chatRender: "Render"
        }
    }
}
