import Foundation

nonisolated enum BinaryKind: Sendable {
    case cli, ffmpeg

    var fileName: String {
        switch self {
        case .cli: "TwitchDownloaderCLI"
        case .ffmpeg: "ffmpeg"
        }
    }
}

nonisolated enum LocateResult: Equatable, Sendable {
    case found(URL)
    case missing(BinaryKind, searched: [URL])

    var url: URL? {
        if case .found(let url) = self { return url }
        return nil
    }

    /// A message the UI can show as-is when the binary is missing.
    var problem: String? {
        guard case .missing(let kind, let searched) = self else { return nil }
        let places = searched.map { $0.path(percentEncoded: false) }.joined(separator: "\n")
        let hint = switch kind {
        case .cli: "Set the TwitchDownloaderCLI path in Settings (⌘,)."
        case .ffmpeg: "Install it with `brew install ffmpeg` or set the path in Settings (⌘,)."
        }
        return "\(kind.fileName) not found. \(hint)\nLooked in:\n\(places)"
    }
}

/// Finds TwitchDownloaderCLI and ffmpeg.
///
/// Order: the path set in Settings, then the project's `bin/` folder (debug builds
/// only — the built app runs from DerivedData, so the folder is found via `#filePath`),
/// then common install locations.
nonisolated struct BinaryLocator: Sendable {
    var isExecutable: @Sendable (URL) -> Bool
    var projectBinDirectory: URL?
    var homeDirectory: URL

    func locate(_ kind: BinaryKind, settingsPath: String?) -> LocateResult {
        let candidates = candidates(for: kind, settingsPath: settingsPath)
        if let hit = candidates.first(where: isExecutable) { return .found(hit) }
        return .missing(kind, searched: candidates)
    }

    func candidates(for kind: BinaryKind, settingsPath: String?) -> [URL] {
        var urls: [URL] = []
        if let settingsPath, !settingsPath.trimmingCharacters(in: .whitespaces).isEmpty {
            let expanded = (settingsPath.trimmingCharacters(in: .whitespaces) as NSString).expandingTildeInPath
            urls.append(URL(fileURLWithPath: expanded))
        }
        let projectBin = projectBinDirectory.map { $0.appending(path: kind.fileName) }
        let common = ["/opt/homebrew/bin", "/usr/local/bin"].map {
            URL(fileURLWithPath: $0).appending(path: kind.fileName)
        }
        switch kind {
        case .cli:
            urls += [projectBin].compactMap { $0 }
            urls.append(homeDirectory.appending(path: "bin").appending(path: kind.fileName))
            urls += common
        case .ffmpeg:
            urls += common
            urls += [projectBin].compactMap { $0 }
        }
        // Drop duplicates while keeping order.
        var seen = Set<String>()
        return urls.filter { seen.insert($0.standardizedFileURL.path(percentEncoded: false)).inserted }
    }

    static let live = BinaryLocator(
        isExecutable: isExecutableFile,
        projectBinDirectory: defaultProjectBinDirectory,
        homeDirectory: FileManager.default.homeDirectoryForCurrentUser
    )

    /// An executable regular file. `FileManager.isExecutableFile` alone is also true for
    /// folders (their search permission), so a folder in Settings would count as "found".
    @Sendable static func isExecutableFile(_ url: URL) -> Bool {
        let path = url.path(percentEncoded: false)
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
            && !isDirectory.boolValue
            && FileManager.default.isExecutableFile(atPath: path)
    }

    /// `<project root>/bin` in debug builds; this file lives at
    /// `<root>/Twitch Downloader/Core/BinaryLocator.swift`.
    static var defaultProjectBinDirectory: URL? {
        #if DEBUG
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // Core
            .deletingLastPathComponent() // Twitch Downloader
            .deletingLastPathComponent() // project root
            .appending(path: "bin", directoryHint: .isDirectory)
        #else
        nil
        #endif
    }
}
