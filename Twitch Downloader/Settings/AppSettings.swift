import Foundation

/// UserDefaults keys shared by `@AppStorage` views and non-view code.
nonisolated enum SettingsKey {
    static let cliPath = "cliPath"
    static let ffmpegPath = "ffmpegPath"
    static let outputFolder = "outputFolder"
    static let defaultQuality = "defaultQuality"
    static let collisionPolicy = "collisionPolicy"
    // The VOD tab's "Also download chat" choices, remembered between launches.
    static let vodIncludesChat = "vodIncludesChat"
    static let vodChatFormat = "vodChatFormat"
    static let vodChatEmbedImages = "vodChatEmbedImages"
}

/// Read-only view of the settings for code that isn't a SwiftUI view (the queue reads
/// these when each job starts, so changes apply to jobs already queued).
nonisolated struct AppSettings {
    let defaults: UserDefaults

    static var defaultOutputFolderPath: String {
        (FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: "Downloads"))
            .path(percentEncoded: false)
    }

    var cliPath: String { defaults.string(forKey: SettingsKey.cliPath) ?? "" }
    var ffmpegPath: String { defaults.string(forKey: SettingsKey.ffmpegPath) ?? "" }

    var outputFolder: URL {
        let stored = defaults.string(forKey: SettingsKey.outputFolder) ?? ""
        let path = stored.isEmpty ? Self.defaultOutputFolderPath : (stored as NSString).expandingTildeInPath
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    var defaultQuality: QualityChoice {
        QualityChoice(storedValue: defaults.string(forKey: SettingsKey.defaultQuality) ?? "")
    }

    var collisionPolicy: CollisionPolicy {
        defaults.string(forKey: SettingsKey.collisionPolicy).flatMap(CollisionPolicy.init(rawValue:)) ?? .rename
    }
}
