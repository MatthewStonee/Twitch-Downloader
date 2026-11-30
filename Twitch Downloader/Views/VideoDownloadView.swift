import SwiftUI
import UniformTypeIdentifiers

struct VideoDownloadView: View {
    var isSelected: Bool

    @Environment(AppEnvironment.self) private var environment
    @AppStorage(SettingsKey.outputFolder) private var outputFolder = AppSettings.defaultOutputFolderPath
    @AppStorage(SettingsKey.defaultQuality) private var defaultQuality = QualityChoice.best.label
    @AppStorage(SettingsKey.cliPath) private var cliPath = ""
    @AppStorage(SettingsKey.ffmpegPath) private var ffmpegPath = ""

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
            }
            if form.trimEnabled {
                TrimFields(start: $form.trimStart, end: $form.trimEnd,
                           duration: loader.info?.durationSeconds, identifier: "vod")
            }
            Divider()
            OutputFileField(path: $form.outputPath,
                            allowedContentTypes: form.quality == .audioOnly ? [.mpeg4Audio] : [.mpeg4Movie],
                            suggestedName: "\(baseName).\(fileExtension)", defaultFolder: folderURL, identifier: "vod")
            if form.quality == .audioOnly {
                Text("Audio only saves an .m4a file.").font(.callout).foregroundStyle(.secondary)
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
        .onChange(of: form.quality) { refreshOutputPath() }
        .onChange(of: outputFolder) { refreshOutputPath() }
    }

    // MARK: Derived state

    private var videoID: String? {
        if case .vod(let id) = TwitchID.parse(form.input) { return id }
        return nil
    }

    private var folderURL: URL { URL(fileURLWithPath: (outputFolder as NSString).expandingTildeInPath, isDirectory: true) }
    private var baseName: String { FileNamer.baseName(id: videoID ?? "vod", info: loader.info) }
    private var fileExtension: String { form.quality == .audioOnly ? "m4a" : "mp4" }

    private var validation: Validated<JobOptions> {
        form.validate(durationSeconds: loader.info?.durationSeconds)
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
            if case .named(let name) = QualityChoice(storedValue: defaultQuality),
               info.qualities.contains(where: { $0.name == name }) {
                form.quality = .named(name)
            }
            refreshOutputPath()
        }
    }

    private func refreshOutputPath() {
        guard form.outputPath.isEmpty || form.outputPath == autoOutputPath else { return }
        let path = videoID == nil ? "" : FileNamer.path(folder: folderURL, baseName: baseName, ext: fileExtension)
        form.outputPath = path
        autoOutputPath = path
    }

    private func download() {
        guard canDownload, let options = validation.value else { return }
        environment.enqueue(options, title: loader.info?.title ?? videoID ?? "VOD")
        form.input = ""
        form.outputPath = ""
        form.trimEnabled = false
        form.trimStart = ""
        form.trimEnd = ""
        autoOutputPath = ""
        loader.reset()
    }
}
