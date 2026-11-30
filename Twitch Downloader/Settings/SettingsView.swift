import AppKit
import SwiftUI

struct SettingsView: View {
    @Environment(AppEnvironment.self) private var environment
    @AppStorage(SettingsKey.cliPath) private var cliPath = ""
    @AppStorage(SettingsKey.ffmpegPath) private var ffmpegPath = ""
    @AppStorage(SettingsKey.outputFolder) private var outputFolder = AppSettings.defaultOutputFolderPath
    @AppStorage(SettingsKey.defaultQuality) private var defaultQuality = QualityChoice.best.label
    @AppStorage(SettingsKey.collisionPolicy) private var collisionPolicy = CollisionPolicy.rename
    @AppStorage(SettingsKey.downloadThreads) private var downloadThreads = AppSettings.defaultDownloadThreads

    /// Common Twitch renditions. Clips use the matching height (e.g. 1080p) when available.
    static let qualityPresets = ["Best", "1080p60", "1080p30", "720p60", "720p30", "480p30", "360p30", "160p30",
                                 "Audio only", "Worst"]

    var body: some View {
        Form {
            Section {
                BinaryPathRow(title: "TwitchDownloaderCLI", path: $cliPath,
                              result: environment.locateCLI(settingsPath: cliPath), identifier: "settings.cliPath")
                BinaryPathRow(title: "FFmpeg", path: $ffmpegPath,
                              result: environment.locateFFmpeg(settingsPath: ffmpegPath), identifier: "settings.ffmpegPath")
            } header: {
                Text("Tools")
            } footer: {
                Text("Leave a path empty to search automatically: the project's bin/ folder (debug builds), ~/bin, /opt/homebrew/bin and /usr/local/bin.")
                    .foregroundStyle(.secondary)
            }

            Section {
                LabeledContent("Default folder") {
                    HStack {
                        TextField("Default folder", text: $outputFolder)
                            .labelsHidden()
                            .truncationMode(.head)
                            .accessibilityIdentifier("settings.outputFolder")
                        Button("Choose…", action: chooseFolder)
                    }
                }
                Picker("Default quality", selection: $defaultQuality) {
                    ForEach(Self.qualityPresets, id: \.self) { Text($0).tag($0) }
                }
                .accessibilityIdentifier("settings.defaultQuality")
                Picker("If the file exists", selection: $collisionPolicy) {
                    Text("Keep both (add a number)").tag(CollisionPolicy.rename)
                    Text("Replace it").tag(CollisionPolicy.overwrite)
                }
                .accessibilityIdentifier("settings.collision")
                LabeledContent("Download threads") {
                    Stepper(value: $downloadThreads, in: AppSettings.downloadThreadRange) {
                        Text("\(downloadThreads)").monospacedDigit()
                    }
                    .accessibilityIdentifier("settings.downloadThreads")
                }
            } header: {
                Text("Downloads")
            } footer: {
                Text("“Keep both” saves as “name (1).mp4” instead of replacing an existing file. Threads apply to VOD and chat downloads: more can be faster, but very high values may get rate-limited by Twitch.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 560)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.directoryURL = URL(fileURLWithPath: (outputFolder as NSString).expandingTildeInPath)
        if panel.runModal() == .OK, let url = panel.url {
            outputFolder = url.path(percentEncoded: false)
        }
    }
}

/// A binary path override with live "found / not found" feedback.
struct BinaryPathRow: View {
    let title: String
    @Binding var path: String
    let result: LocateResult
    let identifier: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            LabeledContent(title) {
                HStack {
                    TextField(title, text: $path, prompt: Text("Automatic"))
                        .labelsHidden()
                        .truncationMode(.head)
                        .accessibilityIdentifier(identifier)
                    Button("Choose…", action: choose)
                }
            }
            switch result {
            case .found(let url):
                Label("Using \(url.path(percentEncoded: false))", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .font(.caption)
                    .textSelection(.enabled)
            case .missing:
                Label(result.problem ?? "Not found", systemImage: "xmark.octagon.fill")
                    .foregroundStyle(.red)
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.showsHiddenFiles = true
        panel.treatsFilePackagesAsDirectories = true
        if let url = result.url { panel.directoryURL = url.deletingLastPathComponent() }
        if panel.runModal() == .OK, let url = panel.url {
            path = url.path(percentEncoded: false)
        }
    }
}
