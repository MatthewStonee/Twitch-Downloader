import Foundation

/// Suggested output file names.
nonisolated enum FileNamer {

    /// Makes text safe as a macOS file name: no `/` or `:`, no control characters,
    /// no leading dot, collapsed whitespace, at most `maxLength` characters.
    static func safeFileName(_ raw: String, maxLength: Int = 120) -> String {
        var text = raw.unicodeScalars
            .map { CharacterSet.controlCharacters.contains($0) ? " " : String($0) }
            .joined()
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        text = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        while text.hasPrefix(".") { text.removeFirst() }
        if text.count > maxLength {
            text = String(text.prefix(maxLength)).trimmingCharacters(in: .whitespaces)
        }
        return text.isEmpty ? "Untitled" : text
    }

    /// "Channel - Title" when info is known, otherwise the id.
    static func baseName(id: String, info: MediaInfo?) -> String {
        guard let info else { return safeFileName(id) }
        let title = info.title.trimmingCharacters(in: .whitespaces)
        if let channel = info.channel, !channel.isEmpty {
            return safeFileName("\(channel) - \(title.isEmpty ? id : title)")
        }
        return safeFileName(title.isEmpty ? id : title)
    }

    static func path(folder: URL, baseName: String, ext: String) -> String {
        folder.appending(path: "\(baseName).\(ext)", directoryHint: .notDirectory).path(percentEncoded: false)
    }

    /// The chat file saved alongside a VOD: same folder, "<video name> - Chat.<ext>"
    /// (the Chat tab's naming, so both tabs agree).
    static func companionChatURL(for videoURL: URL, format: ChatFormat) -> URL {
        let base = videoURL.deletingPathExtension().lastPathComponent
        return videoURL.deletingLastPathComponent()
            .appending(path: "\(base) - Chat.\(format.fileExtension)", directoryHint: .notDirectory)
    }
}
