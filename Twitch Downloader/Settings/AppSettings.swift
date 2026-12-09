import Foundation

/// UserDefaults keys shared by `@AppStorage` views and non-view code.
nonisolated enum SettingsKey {
    static let cliPath = "cliPath"
    static let ffmpegPath = "ffmpegPath"
    static let outputFolder = "outputFolder"
    static let defaultQuality = "defaultQuality"
    static let collisionPolicy = "collisionPolicy"
    static let downloadThreads = "downloadThreads"
    // The VOD tab's "Also download chat" choices, remembered between launches.
    static let vodIncludesChat = "vodIncludesChat"
    static let vodChatFormat = "vodChatFormat"
    static let vodChatEmbedImages = "vodChatEmbedImages"
    // The VOD tab's "Compress" switch and its quality (`CompressionQuality` raw value).
    static let vodCompress = "vodCompress"
    static let vodCompressionQuality = "vodCompressionQuality"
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
        Self.outputFolderURL(stored: defaults.string(forKey: SettingsKey.outputFolder) ?? "")
    }

    /// The folder for a stored Default folder value. Empty (the field was cleared) means
    /// Downloads; `URL(fileURLWithPath: "")` would be the app's working directory.
    static func outputFolderURL(stored: String) -> URL {
        let trimmed = stored.trimmingCharacters(in: .whitespaces)
        let path = trimmed.isEmpty ? defaultOutputFolderPath : (trimmed as NSString).expandingTildeInPath
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    var defaultQuality: QualityChoice {
        QualityChoice(storedValue: defaults.string(forKey: SettingsKey.defaultQuality) ?? "")
    }

    var collisionPolicy: CollisionPolicy {
        defaults.string(forKey: SettingsKey.collisionPolicy).flatMap(CollisionPolicy.init(rawValue:)) ?? .rename
    }

    /// `--threads` for videodownload/chatdownload. The CLI's own default is 4; it warns that
    /// large values may get rate-limited, so the app caps it.
    static let downloadThreadRange = 1...16
    static let defaultDownloadThreads = 4

    var downloadThreads: Int {
        let stored = defaults.integer(forKey: SettingsKey.downloadThreads)  // 0 when unset
        guard stored != 0 else { return Self.defaultDownloadThreads }
        return min(max(stored, Self.downloadThreadRange.lowerBound), Self.downloadThreadRange.upperBound)
    }
}
