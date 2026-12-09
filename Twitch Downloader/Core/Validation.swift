import Foundation

nonisolated struct ValidationIssue: Hashable, Sendable {
    enum Field: Sendable { case input, output, trim, render, binaries }
    var field: Field
    var message: String
}

nonisolated enum Validated<Value> {
    case valid(Value)
    case invalid([ValidationIssue])

    var value: Value? {
        if case .valid(let v) = self { return v }
        return nil
    }

    var issues: [ValidationIssue] {
        if case .invalid(let issues) = self { return issues }
        return []
    }

    var isValid: Bool { value != nil }
}

extension Validated: Sendable where Value: Sendable {}

// MARK: - Forms (raw text the user typed → validated JobOptions)

nonisolated struct ClipForm: Equatable, Sendable {
    var input = ""
    var outputPath = ""
    var quality: QualityChoice = .best

    func validate() -> Validated<JobOptions> {
        var issues: [ValidationIssue] = []
        let slug = Validation.clipSlug(input, issues: &issues)
        let output = Validation.outputURL(outputPath, allowedExtensions: ["mp4"], issues: &issues)
        guard issues.isEmpty, let slug, let output else { return .invalid(issues) }
        return .valid(.clip(ClipDownloadOptions(clipSlug: slug, outputURL: output, quality: quality)))
    }
}

nonisolated struct VideoForm: Equatable, Sendable {
    var input = ""
    var outputPath = ""
    var quality: QualityChoice = .best
    var trimEnabled = false
    var trimStart = ""
    var trimEnd = ""

    /// - Parameters:
    ///   - durationSeconds: the VOD length from "Get Info", when known.
    ///   - compression: the VOD tab's Compress choice; dropped for Audio only (there's no video).
    func validate(durationSeconds: Double? = nil, compression: CompressionQuality? = nil) -> Validated<JobOptions> {
        var issues: [ValidationIssue] = []
        let id = Validation.vodID(input, issues: &issues)
        // The CLI decides video vs audio from the extension (`.m4a` is always audio), so it
        // has to agree with the quality.
        let output = Validation.outputURL(outputPath, allowedExtensions: [Self.fileExtension(for: quality)],
                                          issues: &issues)
        let trim = Validation.trim(enabled: trimEnabled, start: trimStart, end: trimEnd,
                                   duration: durationSeconds, issues: &issues)
        guard issues.isEmpty, let id, let output else { return .invalid(issues) }
        return .valid(.video(VideoDownloadOptions(videoID: id, outputURL: output, quality: quality,
                                                  trimStart: trim.start, trimEnd: trim.end,
                                                  compression: quality == .audioOnly ? nil : compression)))
    }

    /// `m4a` for Audio only, `mp4` for everything else.
    static func fileExtension(for quality: QualityChoice) -> String {
        quality == .audioOnly ? "m4a" : "mp4"
    }

    /// Everything "Add to Queue" should queue. With `chat`, the VOD's chat comes first (it's
    /// quick, so it survives cancelling a long VOD), with the same id and trim, saved next to
    /// the video. The CLI has no combined verb, so these are two ordinary jobs.
    ///
    /// Under Keep Both (`collision: .rename`), a taken name gets a number when the file moves
    /// into place, and the chat finishes first. So the pair is numbered together here
    /// ("Episode (1).mp4" + "Episode (1) - Chat.json"); otherwise a new chat could take the plain
    /// name next to an *older* "Episode.mp4".
    func validateJobs(durationSeconds: Double? = nil, chat: CompanionChat?,
                      compression: CompressionQuality? = nil,
                      collision: CollisionPolicy = .overwrite,
                      fileExists: (URL) -> Bool = { _ in false }) -> Validated<[JobOptions]> {
        let validated = validate(durationSeconds: durationSeconds, compression: compression)
        guard case .valid(let options) = validated, case .video(var video) = options else {
            return .invalid(validated.issues)
        }
        guard let chat else { return .valid([options]) }
        if collision == .rename {
            video.outputURL = OutputPathResolver.firstFree(video.outputURL) {
                fileExists($0) || fileExists(FileNamer.companionChatURL(for: $0, format: chat.format))
            }
        }
        let chatOptions = ChatDownloadOptions(
            id: video.videoID,
            outputURL: FileNamer.companionChatURL(for: video.outputURL, format: chat.format),
            trimStart: video.trimStart, trimEnd: video.trimEnd,
            embedImages: chat.embedImages && chat.format != .txt
        )
        return .valid([.chatDownload(chatOptions), .video(video)])
    }
}

/// The chat download the VOD tab can queue alongside a video.
nonisolated struct CompanionChat: Equatable, Sendable {
    var format: ChatFormat = .json
    var embedImages = false
}

nonisolated struct ChatDownloadForm: Equatable, Sendable {
    var input = ""
    var outputPath = ""
    var format: ChatFormat = .json
    var trimEnabled = false
    var trimStart = ""
    var trimEnd = ""
    var embedImages = false

    func validate(durationSeconds: Double? = nil) -> Validated<JobOptions> {
        var issues: [ValidationIssue] = []
        let id = Validation.anyID(input, issues: &issues)
        let output = Validation.outputURL(outputPath, allowedExtensions: [format.fileExtension], issues: &issues)
        let trim = Validation.trim(enabled: trimEnabled, start: trimStart, end: trimEnd,
                                   duration: durationSeconds, issues: &issues)
        guard issues.isEmpty, let id, let output else { return .invalid(issues) }
        return .valid(.chatDownload(ChatDownloadOptions(
            id: id.value, outputURL: output, trimStart: trim.start, trimEnd: trim.end,
            embedImages: embedImages && format != .txt
        )))
    }
}

nonisolated struct ChatRenderForm: Equatable, Sendable {
    var inputPath = ""
    var outputPath = ""
    var width = 350
    var height = 600
    var framerate = 30
    var fontSize = 12
    var backgroundColor = "#111111"

    func validate() -> Validated<JobOptions> {
        var issues: [ValidationIssue] = []
        let input = Validation.inputChatURL(inputPath, issues: &issues)
        let output = Validation.outputURL(outputPath, allowedExtensions: ["mp4", "mov", "mkv"], issues: &issues)

        func renderIssue(_ message: String) { issues.append(.init(field: .render, message: message)) }
        if width <= 0 || height <= 0 {
            renderIssue("Width and height must be greater than zero.")
        } else if !width.isMultiple(of: 2) || !height.isMultiple(of: 2) {
            renderIssue("Width and height must be even numbers (required by the H.264 encoder).")
        }
        if !(1...240).contains(framerate) { renderIssue("Framerate must be between 1 and 240.") }
        if !(1...200).contains(fontSize) { renderIssue("Font size must be between 1 and 200.") }
        if !HexColor.isValid(backgroundColor) { renderIssue("Background color must be #RRGGBB or #AARRGGBB.") }

        guard issues.isEmpty, let input, let output else { return .invalid(issues) }
        return .valid(.chatRender(ChatRenderOptions(
            inputURL: input, outputURL: output, width: width, height: height,
            framerate: framerate, fontSize: fontSize, backgroundColor: backgroundColor
        )))
    }
}

// MARK: - Shared rules

nonisolated enum Validation {

    static func clipSlug(_ input: String, issues: inout [ValidationIssue]) -> String? {
        guard !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            issues.append(.init(field: .input, message: "Enter a clip URL or ID."))
            return nil
        }
        switch TwitchID.parse(input) {
        case .clip(let slug): return slug
        case .vod: issues.append(.init(field: .input, message: "That's a VOD link. Use the VOD tab for VODs."))
        case nil: issues.append(.init(field: .input, message: "That isn't a valid Twitch clip URL or ID."))
        }
        return nil
    }

    static func vodID(_ input: String, issues: inout [ValidationIssue]) -> String? {
        guard !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            issues.append(.init(field: .input, message: "Enter a VOD URL or ID."))
            return nil
        }
        switch TwitchID.parse(input) {
        case .vod(let id): return id
        case .clip: issues.append(.init(field: .input, message: "That's a clip link. Use the Clip tab for clips."))
        case nil: issues.append(.init(field: .input, message: "That isn't a valid Twitch VOD URL or ID."))
        }
        return nil
    }

    static func anyID(_ input: String, issues: inout [ValidationIssue]) -> TwitchID? {
        guard !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            issues.append(.init(field: .input, message: "Enter a VOD or clip URL or ID."))
            return nil
        }
        guard let id = TwitchID.parse(input) else {
            issues.append(.init(field: .input, message: "That isn't a valid Twitch VOD or clip URL or ID."))
            return nil
        }
        return id
    }

    static func outputURL(_ path: String, allowedExtensions: [String], issues: inout [ValidationIssue]) -> URL? {
        let trimmed = path.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else {
            issues.append(.init(field: .output, message: "Choose an output file."))
            return nil
        }
        let expanded = (trimmed as NSString).expandingTildeInPath
        guard expanded.hasPrefix("/") else {
            issues.append(.init(field: .output, message: "The output must be a full path."))
            return nil
        }
        let url = URL(fileURLWithPath: expanded)
        guard allowedExtensions.contains(url.pathExtension.lowercased()) else {
            let list = allowedExtensions.map { "." + $0 }.joined(separator: " or ")
            issues.append(.init(field: .output, message: "The output file must end in \(list)."))
            return nil
        }
        // The CLI writes a staging file in this folder and pastes its path into an FFmpeg
        // argument string, where a `"` splits it. A `"` in the file name is fine: the CLI never
        // sees the real name (see `JobQueue`).
        guard !url.deletingLastPathComponent().path(percentEncoded: false).contains("\"") else {
            issues.append(.init(field: .output, message: "The folder's path can't contain double quotes (\")."))
            return nil
        }
        return url
    }

    static func inputChatURL(_ path: String, issues: inout [ValidationIssue]) -> URL? {
        let trimmed = path.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else {
            issues.append(.init(field: .input, message: "Choose a chat JSON file to render."))
            return nil
        }
        let url = URL(fileURLWithPath: (trimmed as NSString).expandingTildeInPath)
        let name = url.lastPathComponent.lowercased()
        guard name.hasSuffix(".json") || name.hasSuffix(".json.gz") else {
            issues.append(.init(field: .input, message: "The chat file must be .json or .json.gz."))
            return nil
        }
        return url
    }

    /// Validates optional start/end times. When trimming is off both are nil.
    static func trim(enabled: Bool, start: String, end: String, duration: Double?,
                     issues: inout [ValidationIssue]) -> (start: Double?, end: Double?) {
        guard enabled else { return (nil, nil) }
        let startText = start.trimmingCharacters(in: .whitespaces)
        let endText = end.trimmingCharacters(in: .whitespaces)
        func issue(_ message: String) { issues.append(.init(field: .trim, message: message)) }

        if startText.isEmpty && endText.isEmpty {
            issue("Enter a start time, an end time, or both.")
            return (nil, nil)
        }
        let startValue = startText.isEmpty ? nil : TimeCode.parse(startText)
        let endValue = endText.isEmpty ? nil : TimeCode.parse(endText)
        if !startText.isEmpty && startValue == nil { issue("Start time isn't valid. Use h:mm:ss, m:ss or seconds.") }
        if !endText.isEmpty && endValue == nil { issue("End time isn't valid. Use h:mm:ss, m:ss or seconds.") }

        // Checked before anything else uses the numbers: huge values used to crash argument building.
        if [startValue, endValue].contains(where: { ($0 ?? 0) > TimeCode.maxSeconds }) {
            issue("Times can't be longer than 100 hours.")
            return (startValue, endValue)
        }

        // An end on its own counts from 0. The CLI ignores `--ending 0s` and downloads everything.
        if let e = endValue, e <= (startValue ?? 0) {
            issue("End time must be after the start time.")
        }
        if let duration {
            if let s = startValue, s >= duration {
                issue("Start time is past the end of the video (\(TimeCode.format(duration))).")
            }
            if let e = endValue, e > duration {
                issue("End time is past the end of the video (\(TimeCode.format(duration))).")
            }
        }
        return (startValue, endValue)
    }

    /// Hides "please fill this in" messages for fields the user hasn't touched yet; the
    /// Download button is disabled anyway, so the form stays calm until there's input.
    static func visible(_ issues: [ValidationIssue], hasInput: Bool, hasOutput: Bool) -> [ValidationIssue] {
        issues.filter { issue in
            switch issue.field {
            case .input: hasInput
            case .output: hasOutput
            case .trim, .render, .binaries: true
            }
        }
    }

    /// Problems that block starting any job: a missing CLI, or a missing ffmpeg when the
    /// job needs it.
    static func binaryIssues(cli: LocateResult, ffmpeg: LocateResult, needsFFmpeg: Bool) -> [ValidationIssue] {
        var issues: [ValidationIssue] = []
        if let problem = cli.problem { issues.append(.init(field: .binaries, message: problem)) }
        if needsFFmpeg, let problem = ffmpeg.problem { issues.append(.init(field: .binaries, message: problem)) }
        return issues
    }
}
