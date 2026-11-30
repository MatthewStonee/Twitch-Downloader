import Foundation

/// Turns job options into TwitchDownloaderCLI arguments. Pure: no I/O, no globals.
///
/// Flags verified against `TwitchDownloaderCLI <verb> --help` (v1.56.5). Long-form
/// flags are used everywhere because they read better in the log panel, and because
/// `-h` means `--chat-height` (not help) in `chatrender`.
nonisolated enum CLIArgumentBuilder {

    /// - Parameters:
    ///   - tempDirectory: passed as `--temp-path` for VOD downloads so the app can delete the
    ///     CLI's segment cache itself (the CLI only cleans up on success).
    ///   - threads: `--threads` for VOD and chat downloads (the only verbs that take it).
    ///     nil omits the flag, leaving the CLI's default of 4.
    static func arguments(for options: JobOptions, ffmpegURL: URL?, collision: CollisionPolicy,
                          tempDirectory: URL? = nil, threads: Int? = nil) -> [String] {
        switch options {
        case .video(let o): videoDownload(o, ffmpegURL: ffmpegURL, collision: collision,
                                          tempDirectory: tempDirectory, threads: threads)
        case .clip(let o): clipDownload(o, ffmpegURL: ffmpegURL, collision: collision)
        case .chatDownload(let o): chatDownload(o, collision: collision, threads: threads)
        case .chatRender(let o): chatRender(o, ffmpegURL: ffmpegURL, collision: collision)
        }
    }

    static func videoDownload(_ o: VideoDownloadOptions, ffmpegURL: URL?, collision: CollisionPolicy,
                              tempDirectory: URL? = nil, threads: Int? = nil) -> [String] {
        var args = ["videodownload", "--id", o.videoID, "--output", path(o.outputURL)]
        if let quality = o.quality.cliValue { args += ["--quality", quality] }
        args += trimArguments(start: o.trimStart, end: o.trimEnd)
        args += threadArguments(threads)
        if let tempDirectory { args += ["--temp-path", path(tempDirectory)] }
        args += ffmpegArguments(ffmpegURL)
        return args + common(collision)
    }

    static func clipDownload(_ o: ClipDownloadOptions, ffmpegURL: URL?, collision: CollisionPolicy) -> [String] {
        var args = ["clipdownload", "--id", o.clipSlug, "--output", path(o.outputURL)]
        if let quality = o.quality.cliValue { args += ["--quality", quality] }
        args += ffmpegArguments(ffmpegURL)
        return args + common(collision)
    }

    static func chatDownload(_ o: ChatDownloadOptions, collision: CollisionPolicy, threads: Int? = nil) -> [String] {
        var args = ["chatdownload", "--id", o.id, "--output", path(o.outputURL)]
        args += trimArguments(start: o.trimStart, end: o.trimEnd)
        args += threadArguments(threads)
        if o.embedImages { args.append("--embed-images") }
        return args + common(collision)
    }

    static func chatRender(_ o: ChatRenderOptions, ffmpegURL: URL?, collision: CollisionPolicy) -> [String] {
        var args = ["chatrender", "--input", path(o.inputURL), "--output", path(o.outputURL)]
        args += [
            "--chat-width", String(o.width),
            "--chat-height", String(o.height),
            "--framerate", String(o.framerate),
            "--font-size", String(o.fontSize),
            "--background-color", o.backgroundColor,
        ]
        args += ffmpegArguments(ffmpegURL)
        return args + common(collision)
    }

    /// `info` for the quality picker. `--log-level Error` keeps status lines out of the
    /// JSON while still reporting failures like an unparseable id.
    static func info(id: String) -> [String] {
        ["info", "--id", id, "--format", "Raw", "--banner=false", "--log-level", "Error"]
    }

    // MARK: - Helpers

    private static func common(_ collision: CollisionPolicy) -> [String] {
        ["--collision", collision.cliValue, "--banner=false"]
    }

    private static func ffmpegArguments(_ url: URL?) -> [String] {
        guard let url else { return [] }
        return ["--ffmpeg-path", path(url)]
    }

    private static func threadArguments(_ threads: Int?) -> [String] {
        guard let threads else { return [] }
        return ["--threads", String(threads)]
    }

    private static func trimArguments(start: Double?, end: Double?) -> [String] {
        var args: [String] = []
        if let start { args += ["--beginning", TimeCode.cliArgument(start)] }
        if let end { args += ["--ending", TimeCode.cliArgument(end)] }
        return args
    }

    private static func path(_ url: URL) -> String {
        url.path(percentEncoded: false)
    }
}
