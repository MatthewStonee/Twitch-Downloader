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
        LabeledContent(label) {
            HStack {
                TextField(label, text: $path, prompt: Text("Output file"))
                    .labelsHidden()
                    .truncationMode(.head)
                    .accessibilityIdentifier("\(identifier).output")
                Button("Choose…", action: choose)
                    .accessibilityIdentifier("\(identifier).chooseOutput")
            }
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
        Picker("Quality", selection: $selection) {
            ForEach(choices, id: \.self) { choice in
                Text(label(for: choice)).tag(choice)
            }
        }
        .accessibilityIdentifier("\(identifier).quality")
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

/// Title / channel / duration after "Get Info", or the loader's error.
struct MediaInfoSummary: View {
    var state: InfoLoader.State

    var body: some View {
        switch state {
        case .idle:
            EmptyView()
        case .loading:
            LabeledContent("Info") { ProgressView().controlSize(.small) }
        case .loaded(let info):
            LabeledContent("Title") { Text(info.title).textSelection(.enabled).lineLimit(2) }
            if let channel = info.channel {
                LabeledContent("Channel") { Text(channel) }
            }
            if let duration = info.durationSeconds {
                LabeledContent("Length") { Text(TimeCode.format(duration)).monospacedDigit() }
            }
        case .failed(let message):
            Label(message, systemImage: "xmark.octagon.fill")
                .foregroundStyle(.red)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// A feature tab: a scrolling grouped form with a fixed footer holding the validation
/// messages and the Download button, so the button never scrolls out of view.
struct FeatureForm<Content: View>: View {
    var issues: [ValidationIssue]
    var buttonTitle = "Download"
    var canSubmit: Bool
    var identifier: String
    var submit: () -> Void
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) {
            Form { content }
                .formStyle(.grouped)
            Divider()
            HStack(alignment: .center, spacing: 12) {
                IssueList(issues: issues)
                Spacer(minLength: 0)
                Button(buttonTitle, action: submit)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSubmit)
                    .accessibilityIdentifier("\(identifier).download")
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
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

/// Optional start/end trim for VOD and chat downloads.
struct TrimFields: View {
    @Binding var enabled: Bool
    @Binding var start: String
    @Binding var end: String
    /// Video length from "Get Info", shown as a hint.
    var duration: Double?
    var identifier: String

    var body: some View {
        Toggle(isOn: $enabled) {
            Text("Trim")
            if let duration {
                Text("Video length \(TimeCode.format(duration))")
            }
        }
        .accessibilityIdentifier("\(identifier).trim")
        if enabled {
            LabeledContent("Start") {
                TextField("Start", text: $start, prompt: Text("0:00:00"))
                    .labelsHidden()
                    .frame(maxWidth: 140)
                    .accessibilityIdentifier("\(identifier).trimStart")
            }
            LabeledContent("End") {
                TextField("End", text: $end, prompt: Text(duration.map(TimeCode.format) ?? "1:00:00"))
                    .labelsHidden()
                    .frame(maxWidth: 140)
                    .accessibilityIdentifier("\(identifier).trimEnd")
            }
        }
    }
}
