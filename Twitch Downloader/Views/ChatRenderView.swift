import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ChatRenderView: View {
    var isSelected: Bool

    @Environment(AppEnvironment.self) private var environment
    @AppStorage(SettingsKey.outputFolder) private var outputFolder = AppSettings.defaultOutputFolderPath
    @AppStorage(SettingsKey.cliPath) private var cliPath = ""
    @AppStorage(SettingsKey.ffmpegPath) private var ffmpegPath = ""

    @State private var form = ChatRenderForm()
    @State private var autoOutputPath = ""

    var body: some View {
        FeatureForm(isSelected: isSelected, title: "Render chat", issues: visibleIssues, buttonTitle: "Queue Render",
                    canSubmit: canRender, identifier: "render", submit: render) {
            VStack(alignment: .leading, spacing: 8) {
                SourceField(label: "Chat JSON", prompt: "Choose a chat file (.json or .json.gz)",
                            text: $form.inputPath, identifier: "render", fileInput: true, action: chooseInput)
                Text("Use a JSON file from the Chat tab. Embed images when downloading for offline rendering.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Divider()
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 12) {
                GridRow {
                    Text("Resolution")
                    HStack(spacing: 5) {
                        numberField("Width", value: $form.width, identifier: "render.width")
                        Text("×").foregroundStyle(.secondary)
                        numberField("Height", value: $form.height, identifier: "render.height")
                    }
                    Text("Framerate")
                    HStack(spacing: 5) {
                        numberField("Framerate", value: $form.framerate, identifier: "render.framerate")
                        Text("fps").foregroundStyle(.secondary)
                    }
                }
                GridRow {
                    Text("Font size")
                    numberField("Font size", value: $form.fontSize, identifier: "render.fontSize")
                    Text("Background")
                    HStack(spacing: 5) {
                        ColorPicker("Background", selection: backgroundColor, supportsOpacity: true)
                            .labelsHidden()
                            .accessibilityIdentifier("render.background")
                        Text(form.backgroundColor).font(.callout.monospaced())
                    }
                }
            }
            Divider()
            OutputFileField(path: $form.outputPath, allowedContentTypes: [.mpeg4Movie],
                            suggestedName: "\(baseName).mp4", defaultFolder: folderURL, identifier: "render")
        }
        .onChange(of: form.inputPath) { refreshOutputPath() }
        .onChange(of: outputFolder) { refreshOutputPath() }
    }

    private func numberField(_ title: String, value: Binding<Int>, identifier: String) -> some View {
        TextField(title, value: value, format: .number.grouping(.never))
            .textFieldStyle(.roundedBorder)
            .multilineTextAlignment(.trailing)
            .frame(width: 56)
            .accessibilityIdentifier(identifier)
    }

    // MARK: Derived state

    private var folderURL: URL { URL(fileURLWithPath: (outputFolder as NSString).expandingTildeInPath, isDirectory: true) }

    private var baseName: String {
        guard !form.inputPath.isEmpty else { return "Chat Render" }
        var name = URL(fileURLWithPath: form.inputPath).lastPathComponent
        for suffix in [".json.gz", ".json"] where name.lowercased().hasSuffix(suffix) {
            name.removeLast(suffix.count)
        }
        return FileNamer.safeFileName(name) + " - Render"
    }

    /// Bridges the hex string the CLI wants with SwiftUI's ColorPicker.
    private var backgroundColor: Binding<Color> {
        Binding {
            guard let c = HexColor.components(form.backgroundColor) else { return .black }
            return Color(.sRGB, red: c.red, green: c.green, blue: c.blue, opacity: c.alpha)
        } set: { color in
            guard let srgb = NSColor(color).usingColorSpace(.sRGB) else { return }
            form.backgroundColor = HexColor.string(red: srgb.redComponent, green: srgb.greenComponent,
                                                   blue: srgb.blueComponent, alpha: srgb.alphaComponent)
        }
    }

    private var validation: Validated<JobOptions> { form.validate() }

    private var binaryIssues: [ValidationIssue] {
        Validation.binaryIssues(cli: environment.locateCLI(settingsPath: cliPath),
                                ffmpeg: environment.locateFFmpeg(settingsPath: ffmpegPath), needsFFmpeg: true)
    }

    private var canRender: Bool { validation.isValid && binaryIssues.isEmpty }

    private var visibleIssues: [ValidationIssue] {
        Validation.visible(validation.issues, hasInput: !form.inputPath.isEmpty, hasOutput: !form.outputPath.isEmpty)
    }

    // MARK: Actions

    private func chooseInput() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.json, .gzip]
        panel.directoryURL = form.inputPath.isEmpty ? folderURL
            : URL(fileURLWithPath: form.inputPath).deletingLastPathComponent()
        if panel.runModal() == .OK, let url = panel.url {
            form.inputPath = url.path(percentEncoded: false)
        }
    }

    private func refreshOutputPath() {
        guard form.outputPath.isEmpty || form.outputPath == autoOutputPath else { return }
        let path = form.inputPath.isEmpty ? "" : FileNamer.path(folder: folderURL, baseName: baseName, ext: "mp4")
        form.outputPath = path
        autoOutputPath = path
    }

    private func render() {
        guard canRender, let options = validation.value else { return }
        let title = URL(fileURLWithPath: form.inputPath).lastPathComponent
        environment.enqueue(options, title: title)
        // Keep the render settings for the next file; clear the files.
        form.inputPath = ""
        form.outputPath = ""
        autoOutputPath = ""
    }
}
