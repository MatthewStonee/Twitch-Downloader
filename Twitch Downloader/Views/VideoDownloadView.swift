import SwiftUI
import UniformTypeIdentifiers

struct VideoDownloadView: View {
    var isSelected: Bool

    @Environment(AppEnvironment.self) private var environment
    @AppStorage(SettingsKey.outputFolder) private var outputFolder = AppSettings.defaultOutputFolderPath
    @AppStorage(SettingsKey.defaultQuality) private var defaultQuality = QualityChoice.best.label
    @AppStorage(SettingsKey.cliPath) private var cliPath = ""
    @AppStorage(SettingsKey.ffmpegPath) private var ffmpegPath = ""
    @AppStorage(SettingsKey.vodIncludesChat) private var includeChat = false
    @AppStorage(SettingsKey.vodChatFormat) private var chatFormat = ChatFormat.json
    @AppStorage(SettingsKey.vodChatEmbedImages) private var chatEmbedImages = false
    @AppStorage(SettingsKey.vodCompress) private var compress = false
    @AppStorage(SettingsKey.vodCompressionQuality) private var compressionQuality = CompressionQuality.balanced

    @State private var form = VideoForm()
    @State private var loader = InfoLoader()
    @State private var autoOutputPath = ""

    var body: some View {
        FeatureForm(isSelected: isSelected, title: "Download a VOD", issues: visibleIssues,
                    canSubmit: canDownload, identifier: "vod", submit: download) {
            VStack(alignment: .leading, spacing: 14) {
                SourceField(label: "VOD URL or ID", prompt: "Paste a Twitch VOD link or ID",
                            text: $form.input, identifier: "vod", actionEnabled: videoID != nil && !loader.isLoading,
                            action: getInfo)
                MediaInfoSummary(state: loader.state, systemImage: FeatureTab.vod.systemImage)
            }
            Divider()
            HStack(spacing: 24) {
                QualityPicker(selection: $form.quality, options: loader.info?.qualities ?? [],
                              allowsAudioOnly: true, identifier: "vod")
                Divider().frame(height: 18)
                Toggle("Trim", isOn: $form.trimEnabled)
                    .toggleStyle(.switch)
                    .accessibilityIdentifier("vod.trim")
                Divider().frame(height: 18)
                Toggle("Include chat", isOn: $includeChat)
                    .toggleStyle(.switch)
                    .help("Also download this VOD's chat. It downloads first, trimmed to match the video.")
                    .accessibilityIdentifier("vod.includeChat")
            }
            if form.trimEnabled {
                TrimFields(start: $form.trimStart, end: $form.trimEnd,
                           duration: loader.info?.durationSeconds, identifier: "vod")
            }
            if includeChat {
                HStack(spacing: 24) {
                    ChatFormatPicker(selection: $chatFormat, identifier: "vod.chatFormat")
                    EmbedImagesToggle(isOn: $chatEmbedImages, format: chatFormat,
                                      identifier: "vod.chatEmbedImages", showsDetail: false)
                }
            }
            // Its own row: next to Trim and Include chat it would overflow the narrowest window.
            if form.quality != .audioOnly {
                CompressControls(isOn: $compress, quality: $compressionQuality,
                                 stream: form.quality.streamName(in: loader.info?.qualities ?? []))
            }
            Divider()
            OutputFileField(path: $form.outputPath,
                            allowedContentTypes: form.quality == .audioOnly ? [.mpeg4Audio] : [.mpeg4Movie],
                            suggestedName: "\(baseName).\(fileExtension)", defaultFolder: folderURL, identifier: "vod")
            if form.quality == .audioOnly {
                Text("Audio only saves an .m4a file.").font(.callout).foregroundStyle(.secondary)
            }
            if includeChat, let chatFileName {
                Text("Chat downloads first, trimmed to match, as “\(chatFileName)” in the same folder.")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("vod.chatOutput")
            }
        }
        .onChange(of: defaultQuality, initial: true) {
            guard form.input.isEmpty else { return }
            form.quality = QualityChoice(storedValue: defaultQuality)
            refreshOutputPath()
        }
        .onChange(of: form.input) {
            loader.reset(unless: videoID.map(TwitchID.vod))
            refreshOutputPath()
        }
        .onChange(of: form.quality) {
            refreshOutputPath()
            switchExtension()
        }
        .onChange(of: outputFolder) { refreshOutputPath() }
    }

    // MARK: Derived state

    private var videoID: String? {
        if case .vod(let id) = TwitchID.parse(form.input) { return id }
        return nil
    }

    private var folderURL: URL { AppSettings.outputFolderURL(stored: outputFolder) }
    private var baseName: String { FileNamer.baseName(id: videoID ?? "vod", info: loader.info) }
    private var fileExtension: String { VideoForm.fileExtension(for: form.quality) }

    private var companionChat: CompanionChat? {
        includeChat ? CompanionChat(format: chatFormat, embedImages: chatEmbedImages) : nil
    }

    /// The Compress choice for the next job (the form drops it for Audio only).
    private var compressionChoice: CompressionQuality? { compress ? compressionQuality : nil }

    private var validation: Validated<[JobOptions]> {
        form.validateJobs(durationSeconds: loader.info?.durationSeconds, chat: companionChat,
                          compression: compressionChoice)
    }

    /// The companion chat's file name, derived from whatever the output field holds now.
    private var chatFileName: String? {
        let path = form.outputPath.trimmingCharacters(in: .whitespaces)
        guard !path.isEmpty else { return nil }
        let videoURL = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        return FileNamer.companionChatURL(for: videoURL, format: chatFormat).lastPathComponent
    }

    private var binaryIssues: [ValidationIssue] {
        Validation.binaryIssues(cli: environment.locateCLI(settingsPath: cliPath),
                                ffmpeg: environment.locateFFmpeg(settingsPath: ffmpegPath), needsFFmpeg: true)
    }

    private var canDownload: Bool { validation.isValid && binaryIssues.isEmpty }

    private var visibleIssues: [ValidationIssue] {
        Validation.visible(validation.issues,
                           hasInput: !form.input.trimmingCharacters(in: .whitespaces).isEmpty,
                           hasOutput: !form.outputPath.isEmpty)
    }

    // MARK: Actions

    private func getInfo() {
        guard let videoID else { return }
        loader.load(.vod(videoID), environment: environment) { info in
            form.quality = QualityChoice.reconciled(form.quality, options: info.qualities,
                                                    default: QualityChoice(storedValue: defaultQuality), isClip: false)
            refreshOutputPath()
        }
    }

    private func refreshOutputPath() {
        guard form.outputPath.isEmpty || form.outputPath == autoOutputPath else { return }
        let path = videoID == nil ? "" : FileNamer.path(folder: folderURL, baseName: baseName, ext: fileExtension)
        form.outputPath = path
        autoOutputPath = path
    }

    /// The CLI picks video or audio from the extension, so a quality change swaps it, even on
    /// a path the user typed (like the Chat tab's format picker).
    private func switchExtension() {
        let path = form.outputPath.trimmingCharacters(in: .whitespaces)
        guard !path.isEmpty, (path as NSString).pathExtension.lowercased() != fileExtension else { return }
        form.outputPath = FileNamer.replacingExtension(of: path, with: fileExtension)
    }

    private func download() {
        // Name a VOD and its chat together against what's on disk now (see `validateJobs`).
        guard canDownload,
              let jobs = form.validateJobs(durationSeconds: loader.info?.durationSeconds, chat: companionChat,
                                           compression: compressionChoice,
                                           collision: environment.settings.collisionPolicy,
                                           fileExists: JobFiles.live.exists).value
        else { return }
        let videoTitle = loader.info?.title ?? videoID ?? "VOD"
        // Same titles as the Chat tab uses, so history rows read the same either way.
        let chatTitle = loader.info.map { "\($0.title) (chat)" } ?? "Chat \(videoID ?? "")"
        for options in jobs {
            let title = if case .chatDownload = options { chatTitle } else { videoTitle }
            environment.enqueue(options, title: title)
        }
        form.input = ""
        form.outputPath = ""
        form.trimEnabled = false
        form.trimStart = ""
        form.trimEnd = ""
        autoOutputPath = ""
        loader.reset()
    }
}

/// The VOD tab's "Compress" switch: re-encode to HEVC after downloading, at a chosen quality.
/// Both choices are remembered between launches. The caption fits the stream about to be
/// downloaded once Get Info has listed it, and warns when the encode probably won't be smaller.
private struct CompressControls: View {
    @Binding var isOn: Bool
    @Binding var quality: CompressionQuality
    /// The stream's name ("1080p60"), or nil before Get Info.
    var stream: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 16) {
                Toggle("Compress", isOn: $isOn)
                    .toggleStyle(.switch)
                    .help("After downloading, re-encode the video to HEVC on the Mac's media engine. "
                        + "Takes extra time; usually saves a lot of space.")
                    .accessibilityIdentifier("vod.compress")
                if isOn {
                    Picker("Compression quality", selection: $quality) {
                        ForEach(CompressionQuality.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                    .accessibilityIdentifier("vod.compressionQuality")
                }
            }
            if isOn {
                let warns = quality.warns(for: stream)
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if warns {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .accessibilityLabel("Warning")
                            .accessibilityIdentifier("vod.compressionWarning")
                    }
                    Text(quality.caption(for: stream))
                        .foregroundStyle(warns ? .primary : .secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("vod.compressionCaption")
                }
                .font(.callout)
            }
        }
    }
}
