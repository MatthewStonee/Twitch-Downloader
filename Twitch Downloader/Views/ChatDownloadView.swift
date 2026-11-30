import SwiftUI
import UniformTypeIdentifiers

struct ChatDownloadView: View {
    @Environment(AppEnvironment.self) private var environment
    @AppStorage(SettingsKey.outputFolder) private var outputFolder = AppSettings.defaultOutputFolderPath
    @AppStorage(SettingsKey.cliPath) private var cliPath = ""

    @State private var form = ChatDownloadForm()
    @State private var loader = InfoLoader()
    @State private var autoOutputPath = ""

    var body: some View {
        FeatureForm(issues: visibleIssues, canSubmit: canDownload, identifier: "chat", submit: download) {
            Section {
                TextField("VOD or clip", text: $form.input, prompt: Text("VOD or clip URL or ID"))
                    .accessibilityIdentifier("chat.input")
                    .onSubmit(getInfo)
                LabeledContent {
                    Button("Get Info", action: getInfo)
                        .disabled(twitchID == nil || loader.isLoading)
                        .accessibilityIdentifier("chat.getInfo")
                } label: {
                    Text("Fetch title and length").foregroundStyle(.secondary)
                }
                MediaInfoSummary(state: loader.state)
            }

            Section {
                Picker("Format", selection: $form.format) {
                    ForEach(ChatFormat.allCases) { format in
                        Text(format.label).tag(format)
                    }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("chat.format")

                Toggle(isOn: $form.embedImages) {
                    Text("Embed images")
                    Text("Stores emotes and badges in the file so it can be rendered offline. Makes the file larger.")
                }
                .disabled(form.format == .txt)
                .accessibilityIdentifier("chat.embedImages")

                TrimFields(enabled: $form.trimEnabled, start: $form.trimStart, end: $form.trimEnd,
                           duration: loader.info?.durationSeconds, identifier: "chat")
            }

            Section {
                OutputFileField(path: $form.outputPath, allowedContentTypes: [contentType],
                                suggestedName: "\(baseName).\(form.format.fileExtension)",
                                defaultFolder: folderURL, identifier: "chat")
            }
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
        environment.queue.enqueue(options, title: title)
        form.input = ""
        form.outputPath = ""
        form.trimEnabled = false
        form.trimStart = ""
        form.trimEnd = ""
        autoOutputPath = ""
        loader.reset()
    }
}
