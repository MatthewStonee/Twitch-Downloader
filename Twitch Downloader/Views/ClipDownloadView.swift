import SwiftUI
import UniformTypeIdentifiers

struct ClipDownloadView: View {
    @Environment(AppEnvironment.self) private var environment
    @AppStorage(SettingsKey.outputFolder) private var outputFolder = AppSettings.defaultOutputFolderPath
    @AppStorage(SettingsKey.defaultQuality) private var defaultQuality = QualityChoice.best.label
    @AppStorage(SettingsKey.cliPath) private var cliPath = ""
    @AppStorage(SettingsKey.ffmpegPath) private var ffmpegPath = ""

    @State private var form = ClipForm()
    @State private var loader = InfoLoader()
    /// The last path we filled in automatically; once the user edits it we stop.
    @State private var autoOutputPath = ""

    var body: some View {
        FeatureForm(issues: visibleIssues, canSubmit: canDownload, identifier: "clip", submit: download) {
            Section {
                TextField("Clip", text: $form.input, prompt: Text("https://clips.twitch.tv/… or clip ID"))
                    .accessibilityIdentifier("clip.input")
                    .onSubmit(getInfo)
                LabeledContent {
                    Button("Get Info", action: getInfo)
                        .disabled(clipID == nil || loader.isLoading)
                        .accessibilityIdentifier("clip.getInfo")
                } label: {
                    Text("Fetch title and available qualities")
                        .foregroundStyle(.secondary)
                }
                MediaInfoSummary(state: loader.state)
            }

            Section {
                QualityPicker(selection: $form.quality, options: loader.info?.qualities ?? [],
                              allowsAudioOnly: false, identifier: "clip")
                OutputFileField(path: $form.outputPath, allowedContentTypes: [.mpeg4Movie],
                                suggestedName: "\(baseName).mp4", defaultFolder: folderURL, identifier: "clip")
            }
        }
        .onAppear {
            // Clips only offer heights ("720p"); a named default is matched after Get Info.
            switch QualityChoice(storedValue: defaultQuality) {
            case .worst: form.quality = .worst
            default: form.quality = .best
            }
            refreshOutputPath()
        }
        .onChange(of: form.input) {
            loader.reset(unless: clipID.map(TwitchID.clip))
            refreshOutputPath()
        }
        .onChange(of: outputFolder) { refreshOutputPath() }
    }

    // MARK: Derived state

    private var clipID: String? {
        if case .clip(let slug) = TwitchID.parse(form.input) { return slug }
        return nil
    }

    private var folderURL: URL { URL(fileURLWithPath: (outputFolder as NSString).expandingTildeInPath, isDirectory: true) }

    private var baseName: String { FileNamer.baseName(id: clipID ?? "clip", info: loader.info) }

    private var validation: Validated<JobOptions> { form.validate() }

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
        guard let clipID else { return }
        loader.load(.clip(clipID), environment: environment) { info in
            // "1080p60" as the default picks the clip's "1080p".
            if case .named(let name) = QualityChoice(storedValue: defaultQuality),
               let match = info.qualities.first(where: { name.hasPrefix($0.name) }) {
                form.quality = match.choice
            }
            refreshOutputPath()
        }
    }

    private func refreshOutputPath() {
        guard form.outputPath.isEmpty || form.outputPath == autoOutputPath else { return }
        let path = clipID == nil ? "" : FileNamer.path(folder: folderURL, baseName: baseName, ext: "mp4")
        form.outputPath = path
        autoOutputPath = path
    }

    private func download() {
        guard canDownload, let options = validation.value else { return }
        environment.queue.enqueue(options, title: loader.info?.title ?? clipID ?? "Clip")
        // Ready for the next clip.
        form.input = ""
        form.outputPath = ""
        autoOutputPath = ""
        loader.reset()
    }
}
