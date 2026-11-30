import SwiftUI
import UniformTypeIdentifiers

struct ChatDownloadView: View {
    var isSelected: Bool

    @Environment(AppEnvironment.self) private var environment
    @AppStorage(SettingsKey.outputFolder) private var outputFolder = AppSettings.defaultOutputFolderPath
    @AppStorage(SettingsKey.cliPath) private var cliPath = ""

    @State private var form = ChatDownloadForm()
    @State private var loader = InfoLoader()
    @State private var autoOutputPath = ""

    var body: some View {
        FeatureForm(isSelected: isSelected, title: "Download chat", issues: visibleIssues,
                    canSubmit: canDownload, identifier: "chat", submit: download) {
            VStack(alignment: .leading, spacing: 14) {
                SourceField(label: "VOD or clip URL or ID", prompt: "Paste a Twitch VOD or clip link, or an ID",
                            text: $form.input, identifier: "chat", actionEnabled: twitchID != nil && !loader.isLoading,
                            action: getInfo)
                MediaInfoSummary(state: loader.state, systemImage: FeatureTab.chat.systemImage)
            }
            Divider()
            HStack(spacing: 24) {
                Picker("Format", selection: $form.format) {
                    ForEach(ChatFormat.allCases) { format in Text(format.label).tag(format) }
                }
                .pickerStyle(.segmented)
                .tint(.controlFill)
                .fixedSize()
                .accessibilityIdentifier("chat.format")
                Toggle("Trim", isOn: $form.trimEnabled)
                    .toggleStyle(.switch)
                    .accessibilityIdentifier("chat.trim")
            }
            if form.trimEnabled {
                TrimFields(start: $form.trimStart, end: $form.trimEnd,
                           duration: loader.info?.durationSeconds, identifier: "chat")
            }
            Toggle(isOn: $form.embedImages) {
                Text("Embed images")
                Text("Include emotes and badges for offline rendering. This increases file size.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            .disabled(form.format == .txt)
            .accessibilityIdentifier("chat.embedImages")
            Divider()
            OutputFileField(path: $form.outputPath, allowedContentTypes: [contentType],
                            suggestedName: "\(baseName).\(form.format.fileExtension)", defaultFolder: folderURL, identifier: "chat")
        }
        .onAppear(perform: refreshOutputPath)
        .onChange(of: form.input) {
            loader.reset(unless: twitchID)
            refreshOutputPath()
        }
        .onChange(of: form.format) { switchExtension() }
        .onChange(of: outputFolder) { refreshOutputPath() }
    }

    // MARK: Derived state

    private var twitchID: TwitchID? { TwitchID.parse(form.input) }

    private var folderURL: URL { URL(fileURLWithPath: (outputFolder as NSString).expandingTildeInPath, isDirectory: true) }

    private var baseName: String {
        FileNamer.baseName(id: twitchID?.value ?? "chat", info: loader.info) + " - Chat"
    }

    private var contentType: UTType {
        switch form.format {
        case .json: .json
        case .html: .html
        case .txt: .plainText
        }
    }

    private var validation: Validated<JobOptions> {
        form.validate(durationSeconds: loader.info?.durationSeconds)
    }

    private var binaryIssues: [ValidationIssue] {
        // chatdownload doesn't use ffmpeg.
        Validation.binaryIssues(cli: environment.locateCLI(settingsPath: cliPath),
                                ffmpeg: .found(URL(fileURLWithPath: "/")), needsFFmpeg: false)
    }

    private var canDownload: Bool { validation.isValid && binaryIssues.isEmpty }

    private var visibleIssues: [ValidationIssue] {
        Validation.visible(validation.issues,
                           hasInput: !form.input.trimmingCharacters(in: .whitespaces).isEmpty,
                           hasOutput: !form.outputPath.isEmpty)
    }

    // MARK: Actions

    private func getInfo() {
        guard let twitchID else { return }
        loader.load(twitchID, environment: environment) { _ in refreshOutputPath() }
    }

    private func refreshOutputPath() {
        guard form.outputPath.isEmpty || form.outputPath == autoOutputPath else { return }
        let path = twitchID == nil ? "" : FileNamer.path(folder: folderURL, baseName: baseName,
                                                         ext: form.format.fileExtension)
        form.outputPath = path
        autoOutputPath = path
    }

    /// Changing the format swaps the extension, even on a path the user picked.
    private func switchExtension() {
        if form.format == .txt { form.embedImages = false }
        guard !form.outputPath.isEmpty else { return }
        let wasAuto = form.outputPath == autoOutputPath
        let url = URL(fileURLWithPath: (form.outputPath as NSString).expandingTildeInPath)
        form.outputPath = url.deletingPathExtension().appendingPathExtension(form.format.fileExtension)
            .path(percentEncoded: false)
        if wasAuto { autoOutputPath = form.outputPath }
    }

    private func download() {
        guard canDownload, let options = validation.value else { return }
        let title = loader.info.map { "\($0.title) (chat)" } ?? "Chat \(twitchID?.value ?? "")"
        environment.enqueue(options, title: title)
        form.input = ""
        form.outputPath = ""
        form.trimEnabled = false
        form.trimStart = ""
        form.trimEnd = ""
        autoOutputPath = ""
        loader.reset()
    }
}
