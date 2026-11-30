import SwiftUI

enum FeatureTab: String, CaseIterable, Identifiable {
    case vod, clip, chat

    var id: String { rawValue }

    var title: String {
        switch self {
        case .vod: "VOD"
        case .clip: "Clip"
        case .chat: "Chat"
        }
    }

    var systemImage: String {
        switch self {
        case .vod: "play.rectangle"
        case .clip: "film"
        case .chat: "text.bubble"
        }
    }
}

struct ContentView: View {
    @Environment(AppEnvironment.self) private var environment
    @AppStorage(SettingsKey.cliPath) private var cliPath = ""
    @AppStorage(SettingsKey.ffmpegPath) private var ffmpegPath = ""
    @SceneStorage("selectedTab") private var selectedTab = FeatureTab.vod

    var body: some View {
        VSplitView {
            VStack(spacing: 0) {
                BinaryStatusBanner(problems: binaryProblems)
                TabView(selection: $selectedTab) {
                    VideoDownloadView()
                        .tabItem { Label(FeatureTab.vod.title, systemImage: FeatureTab.vod.systemImage) }
                        .tag(FeatureTab.vod)
                    ClipDownloadView()
                        .tabItem { Label(FeatureTab.clip.title, systemImage: FeatureTab.clip.systemImage) }
                        .tag(FeatureTab.clip)
                    ChatDownloadView()
                        .tabItem { Label(FeatureTab.chat.title, systemImage: FeatureTab.chat.systemImage) }
                        .tag(FeatureTab.chat)
                }
                .padding(12)
            }
            .frame(minHeight: 360, idealHeight: 440)

            QueuePanel()
                .frame(minHeight: 260, idealHeight: 360)
        }
        .frame(minWidth: 640, minHeight: 640)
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
