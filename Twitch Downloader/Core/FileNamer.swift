import Foundation

/// Suggested output file names.
nonisolated enum FileNamer {

    /// Makes text safe as a macOS file name: no `/` or `:`, no control characters,
    /// no leading dot, collapsed whitespace, at most `maxUTF16Length` UTF-16 units.
    ///
    /// macOS limits a name to 255 UTF-16 units (not characters: an emoji is 2–11 units). The
    /// default leaves room for " - Chat", " (12)", " (incomplete)" and the extension.
    static func safeFileName(_ raw: String, maxUTF16Length: Int = 200) -> String {
        var text = raw.unicodeScalars
            .map { isStripped($0) ? " " : String($0) }
            .joined()
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        text = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        while text.hasPrefix(".") { text.removeFirst() }
        if text.utf16.count > maxUTF16Length {
            var cut = ""
            for character in text {
                guard cut.utf16.count + character.utf16.count <= maxUTF16Length else { break }
                cut.append(character)
            }
            text = cut.trimmingCharacters(in: .whitespaces)
        }
        return text.isEmpty ? "Untitled" : text
    }

    /// Control and format characters (Cc, Cf: newlines, bidi overrides, soft hyphens) become
    /// spaces, except the zero-width joiners that emoji sequences and some scripts depend on.
    private static func isStripped(_ scalar: Unicode.Scalar) -> Bool {
        guard scalar != "\u{200C}", scalar != "\u{200D}" else { return false }
        return CharacterSet.controlCharacters.contains(scalar)
    }

    /// Swaps a path's extension, keeping any `~` and dots in the name ("Ver. 2.0.mp4").
    static func replacingExtension(of path: String, with ext: String) -> String {
        let ns = path as NSString
        return ns.pathExtension.isEmpty ? "\(path).\(ext)" : "\(ns.deletingPathExtension).\(ext)"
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
