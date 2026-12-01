import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// A path text field plus a "Choose…" button that opens a save panel.
struct OutputFileField: View {
    var label = "Save to"
    @Binding var path: String
    var allowedContentTypes: [UTType]
    var suggestedName: String
    var defaultFolder: URL
    var identifier: String

    var body: some View {
        HStack(spacing: 12) {
            Text(label).fontWeight(.medium)
            TextField(label, text: $path, prompt: Text("Output file"))
                .textFieldStyle(.roundedBorder)
                .truncationMode(.head)
                .accessibilityLabel(label)
                .help(path)
                .accessibilityIdentifier("\(identifier).output")
            Button("Choose…", action: choose)
                .accessibilityIdentifier("\(identifier).chooseOutput")
        }
    }

    private func choose() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = allowedContentTypes
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        if path.isEmpty {
            panel.directoryURL = defaultFolder
            panel.nameFieldStringValue = suggestedName
        } else {
            let current = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
            panel.directoryURL = current.deletingLastPathComponent()
            panel.nameFieldStringValue = current.lastPathComponent
        }
        if panel.runModal() == .OK, let url = panel.url {
            path = url.path(percentEncoded: false)
        }
    }
}

/// Best / the video's real qualities / Audio only / Worst.
struct QualityPicker: View {
    @Binding var selection: QualityChoice
    var options: [QualityOption]
    var allowsAudioOnly: Bool
    var identifier: String

    var body: some View {
        HStack(spacing: 12) {
            // A narrow VOD row would otherwise squeeze the label into "Qu/ali/ty": the
            // picker's width is fixed, so the label was the only part that could give.
            Text("Quality").fontWeight(.medium).fixedSize()
            Picker("Quality", selection: $selection) {
                ForEach(choices, id: \.self) { choice in
                    Text(label(for: choice)).tag(choice)
                }
            }
            .labelsHidden()
            // Room for the longest name, so the row doesn't shift when the choice changes;
            // a shorter pop-up stays next to its label instead of centering in the slot.
            .frame(width: 168, alignment: .leading)
            .accessibilityIdentifier("\(identifier).quality")
        }
    }

    private var choices: [QualityChoice] {
        var list: [QualityChoice] = [.best]
        list += options.filter { !$0.isAudioOnly }.map(\.choice)
        if allowsAudioOnly { list.append(.audioOnly) }
        list.append(.worst)
        // Keep a remembered choice (e.g. the default quality) selectable before info loads.
        if !list.contains(selection) { list.insert(selection, at: 1) }
        return list
    }

    private func label(for choice: QualityChoice) -> String {
        if case .named(let name) = choice, let option = options.first(where: { $0.name == name }) {
            return option.label
        }
        return choice.label
    }
}

/// Validation messages under a form.
struct IssueList: View {
    var issues: [ValidationIssue]

    var body: some View {
        if !issues.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(issues, id: \.self) { issue in
                    Label(issue.message, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("issues")
        }
    }
}

/// Common first control for remote media and local chat files.
struct SourceField: View {
    let label: String
    let prompt: String
    @Binding var text: String
    let identifier: String
    var fileInput = false
    var actionEnabled = true
    let action: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: fileInput ? "doc.text" : "link")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                TextField(label, text: $text, prompt: Text(prompt))
                    .textFieldStyle(.plain)
                    .font(.system(size: 15))
                    .focused($focused)
                    .accessibilityLabel(label)
                    .accessibilityIdentifier("\(identifier).input")
                    .onSubmit { if !fileInput && actionEnabled { action() } }
            }
            .padding(.horizontal, 11)
            .frame(height: 38)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 7))
            .overlay {
                RoundedRectangle(cornerRadius: 7)
                    .strokeBorder(focused ? Color.accentColor : Color(nsColor: .separatorColor),
                                  lineWidth: focused ? 2 : 1)
                    .allowsHitTesting(false)
            }
            Button(fileInput ? "Choose…" : "Get Info", action: action)
                .disabled(!actionEnabled)
                .accessibilityIdentifier("\(identifier).\(fileInput ? "chooseInput" : "getInfo")")
        }
        .defaultFocus($focused, true)
        .task {
            // The outgoing editor relinquishes its field editor during the tab change.
            await Task.yield()
            if !Task.isCancelled { focused = true }
        }
        .onChange(of: text) { _, value in
            if value.isEmpty { focused = true }
        }
    }
}

struct MediaInfoSummary: View {
    var state: InfoLoader.State
    var systemImage: String

    var body: some View {
        switch state {
        case .idle:
            EmptyView()
        case .loading:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Getting info…").foregroundStyle(.secondary)
            }
        case .loaded(let info):
            HStack(spacing: 12) {
                Image(systemName: systemImage)
                    .font(.title2)
                    .foregroundStyle(.tint)
                    .frame(width: 44, height: 44)
                    .background(Color.accentColor.opacity(0.11), in: RoundedRectangle(cornerRadius: 9))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(info.title).font(.title3.weight(.semibold)).textSelection(.enabled).lineLimit(2)
                    let detail = [info.channel, info.durationSeconds.map(TimeCode.format)].compactMap { $0 }
                    if !detail.isEmpty {
                        Text(detail.joined(separator: "  ·  ")).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
            }
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.circle")
                .foregroundStyle(.red)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Only the editor scrolls. Its action and the activity bar remain within reach.
struct FeatureForm<Content: View>: View {
    var isSelected: Bool
    var title: String
    var issues: [ValidationIssue]
    var buttonTitle = "Add to Queue"
    var canSubmit: Bool
    var identifier: String
    var submit: () -> Void
    @ViewBuilder var content: Content

    var body: some View {
        if isSelected {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        Text(title)
                            .font(.system(size: 27, weight: .bold))
                            .accessibilityAddTraits(.isHeader)
                        content
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 28)
                    .padding(.vertical, 22)
                }
                HStack(spacing: 12) {
                    IssueList(issues: issues)
                    Spacer(minLength: 0)
                    Button(buttonTitle, systemImage: "arrow.down.to.line", action: submit)
                        .buttonStyle(.borderedProminent)
                        .tint(.controlFill)
                        .buttonBorderShape(.roundedRectangle(radius: 7))
                        .fontWeight(.semibold)
                        .controlSize(.large)
                        .fixedSize()
                        .keyboardShortcut(.defaultAction)
                        .disabled(!canSubmit)
                        .accessibilityIdentifier("\(identifier).download")
                }
                .padding(.horizontal, 28)
                .padding(.vertical, 10)
            }
            .background(Color(nsColor: .controlBackgroundColor))
        }
    }
}

/// Shown above the tabs when TwitchDownloaderCLI or ffmpeg can't be found.
struct BinaryStatusBanner: View {
    var problems: [String]

    var body: some View {
        if !problems.isEmpty {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.yellow)
                    .font(.title3)
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(problems, id: \.self) { problem in
                        Text(problem).font(.callout).textSelection(.enabled)
                    }
                }
                Spacer()
                SettingsLink { Text("Open Settings…") }
            }
            .padding(10)
            .background(.yellow.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            .padding([.horizontal, .top], 12)
            .accessibilityIdentifier("binaryBanner")
        }
    }
}

/// JSON / HTML / Text for chat downloads (Chat tab and the VOD tab's companion chat).
struct ChatFormatPicker: View {
    @Binding var selection: ChatFormat
    var identifier: String

    var body: some View {
        Picker("Format", selection: $selection) {
            ForEach(ChatFormat.allCases) { format in Text(format.label).tag(format) }
        }
        .pickerStyle(.segmented)
        .tint(.controlFill)
        .fixedSize()
        .accessibilityIdentifier(identifier)
    }
}

/// `--embed-images`; meaningless for plain text, so disabled there.
struct EmbedImagesToggle: View {
    @Binding var isOn: Bool
    var format: ChatFormat
    var identifier: String
    /// false puts the explanation in a tooltip, for a single-row layout.
    var showsDetail = true

    private let detail = "Include emotes and badges for offline rendering. This increases file size."

    var body: some View {
        Toggle(isOn: $isOn) {
            Text("Embed images")
            if showsDetail {
                Text(detail).font(.callout).foregroundStyle(.secondary)
            }
        }
        .help(detail)
        .disabled(format == .txt)
        .accessibilityIdentifier(identifier)
    }
}

/// Visible only when the tool's Trim switch is on.
struct TrimFields: View {
    @Binding var start: String
    @Binding var end: String
    var duration: Double?
    var identifier: String

    var body: some View {
        HStack(spacing: 10) {
            Text("Start")
            TextField("Start", text: $start, prompt: Text("0:00:00"))
                .accessibilityIdentifier("\(identifier).trimStart")
            Text("End")
            TextField("End", text: $end, prompt: Text(duration.map(TimeCode.format) ?? "1:00:00"))
                .accessibilityIdentifier("\(identifier).trimEnd")
        }
        .textFieldStyle(.roundedBorder)
        .monospacedDigit()
        .frame(maxWidth: 380)
    }
}
