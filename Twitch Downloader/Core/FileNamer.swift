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
        text = truncated(text, maxUTF16Length: maxUTF16Length).trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? "Untitled" : text
    }

    /// The longest prefix of whole Characters that fits in `maxUTF16Length` UTF-16 units.
    static func truncated(_ text: String, maxUTF16Length: Int) -> String {
        guard text.utf16.count > maxUTF16Length else { return text }
        var cut = ""
        for character in text {
            guard cut.utf16.count + character.utf16.count <= maxUTF16Length else { break }
            cut.append(character)
        }
        return cut
    }

    /// Where the CLI writes before the file moves to `destination` (see `JobQueue`): the same
    /// folder, so the move is a rename on one volume; a name unique to the job; the same
    /// extension, because the CLI picks the format from it; and no `"`, because the CLI pastes
    /// paths into an FFmpeg argument string where a `"` splits the path.
    /// "XBOX - Match "Final".mp4" → "XBOX - Match 'Final'.partial-1a2b3c4d.mp4".
    /// The compress step writes its encode next to it with `tag: "compressing"`.
    static func stagingURL(for destination: URL, jobID: UUID, tag tagName: String = "partial") -> URL {
        let ext = destination.pathExtension
        let tag = ".\(tagName)-" + jobID.uuidString.prefix(8).lowercased()
        let base = destination.deletingPathExtension().lastPathComponent.replacingOccurrences(of: "\"", with: "'")
        // A name the user typed may already be close to the 255-unit limit.
        let room = 255 - tag.utf16.count - ext.utf16.count - 1
        return destination.deletingLastPathComponent()
            .appending(path: "\(truncated(base, maxUTF16Length: room))\(tag).\(ext)", directoryHint: .notDirectory)
    }

    /// Where a failed job's partial output is kept: "<name> (incomplete).<ext>".
    static func incompleteURL(for destination: URL) -> URL {
        let base = destination.deletingPathExtension().lastPathComponent
        return destination.deletingLastPathComponent()
            .appending(path: "\(base) (incomplete).\(destination.pathExtension)", directoryHint: .notDirectory)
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
