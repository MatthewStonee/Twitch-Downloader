import SwiftUI

enum FeatureTab: String, CaseIterable, Identifiable {
    case vod, clip, chat, render

    var id: String { rawValue }

    var title: String {
        switch self {
        case .vod: "VOD"
        case .clip: "Clip"
        case .chat: "Chat"
        case .render: "Render"
        }
    }

    var systemImage: String {
        switch self {
        case .vod: "play.rectangle"
        case .clip: "film"
        case .chat: "text.bubble"
        case .render: "rectangle.stack.badge.play"
        }
    }
}

struct ContentView: View {
    @Environment(AppEnvironment.self) private var environment
    @AppStorage(SettingsKey.cliPath) private var cliPath = ""
    @AppStorage(SettingsKey.ffmpegPath) private var ffmpegPath = ""
    @SceneStorage("selectedTab") private var storedTab = FeatureTab.vod
    @State private var uiTestTab = FeatureTab.vod

    /// The restored tab in normal use; UI tests always start on VOD.
    private var selectedTab: Binding<FeatureTab> {
        environment.isUITesting ? $uiTestTab : $storedTab
    }

    var body: some View {
        GeometryReader { geometry in
            VStack(spacing: 0) {
                HStack(spacing: 4) {
                    ForEach(FeatureTab.allCases) { tool in
                        let selected = selectedTab.wrappedValue == tool
                        Button {
                            selectedTab.wrappedValue = tool
                        } label: {
                            Label(tool.title, systemImage: tool.systemImage)
                                .font(.system(size: 13, weight: selected ? .semibold : .medium))
                                .padding(.horizontal, 13)
                                .frame(height: 30)
                                .foregroundStyle(selected ? Color.accentColor : .secondary)
                                .background(selected ? Color.accentColor.opacity(0.12) : .clear,
                                            in: RoundedRectangle(cornerRadius: 7))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .accessibilityIdentifier("tool.\(tool.rawValue)")
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
                Divider()
                BinaryStatusBanner(problems: binaryProblems)
                // The tools own their drafts for the lifetime of the window. Only the
                // selected form mounts its controls, focus targets and keyboard shortcuts.
                ZStack {
                    VideoDownloadView(isSelected: selectedTab.wrappedValue == .vod)
                    ClipDownloadView(isSelected: selectedTab.wrappedValue == .clip)
                    ChatDownloadView(isSelected: selectedTab.wrappedValue == .chat)
                    ChatRenderView(isSelected: selectedTab.wrappedValue == .render)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                Divider()
                QueuePanel(detailHeight: min(340, geometry.size.height * 0.40))
            }
        }
        .frame(minWidth: 640, minHeight: 480)
    }

    private var binaryProblems: [String] {
        [environment.locateCLI(settingsPath: cliPath), environment.locateFFmpeg(settingsPath: ffmpegPath)]
            .compactMap { result -> String? in
                guard case .missing(let kind, _) = result else { return nil }
                return switch kind {
                case .cli: "TwitchDownloaderCLI wasn't found. Downloads are disabled until you set its path."
                case .ffmpeg: "FFmpeg wasn't found. Install it with `brew install ffmpeg` or set its path. VOD, clip and render jobs need it."
                }
            }
    }
}
