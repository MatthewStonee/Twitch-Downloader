import Foundation

/// One finished job in the download history (completed or failed; cancelled jobs aren't kept).
nonisolated struct HistoryEntry: Codable, Identifiable, Equatable, Sendable {

    enum Outcome: Codable, Equatable, Sendable {
        case completed
        case failed(String)
    }

    /// Failed entries keep this many trailing log lines for debugging.
    static let logTailLimit = 50

    /// The job's id, so recording the same job twice replaces rather than duplicates.
    var id: UUID
    var title: String
    /// Exactly what ran, for "Download Again".
    var options: JobOptions
    /// The real file, including a `name (1).ext` rename.
    var outputPath: String
    var finishedAt: Date
    var outcome: Outcome
    var commandLine: String?
    var logTail: [String]?
    /// Set when the VOD was compressed and the compressed file kept. Optional, so history
    /// written before compression existed still decodes.
    var compression: CompressionResult?

    var outputURL: URL { URL(fileURLWithPath: outputPath) }

    var failureMessage: String? {
        if case .failed(let message) = outcome { return message }
        return nil
    }

    /// "VOD 436785577", "Clip BashfulHelpfulSalamanderPrimeMe", "Chat 436785577", "Render chat.json".
    var sourceLabel: String {
        switch options {
        case .video(let o): "VOD \(o.videoID)"
        case .clip(let o): "Clip \(o.clipSlug)"
        case .chatDownload(let o): "Chat \(o.id)"
        case .chatRender(let o): "Render \(o.inputURL.lastPathComponent)"
        }
    }

    /// The selected IDs that the search shows. SwiftUI's List keeps selected IDs that the filter
    /// hides, so acting on the raw selection (Delete) would also hit rows the user can't see.
    static func visibleSelection(_ selection: Set<ID>, in entries: [HistoryEntry], query: String) -> Set<ID> {
        selection.intersection(filter(entries, query: query).map(\.id))
    }

    /// Case-insensitive search over title, source, output path and error message.
    static func filter(_ entries: [HistoryEntry], query: String) -> [HistoryEntry] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return entries }
        return entries.filter { entry in
            [entry.title, entry.sourceLabel, entry.outputPath, entry.failureMessage ?? ""]
                .contains { $0.localizedCaseInsensitiveContains(needle) }
        }
    }
}

/// On-disk format: `{ "version": 1, "entries": [...] }`, newest first.
nonisolated struct HistoryFile: Codable, Equatable, Sendable {
    static let currentVersion = 1

    var version: Int
    var entries: [HistoryEntry]

    enum FormatError: LocalizedError, Equatable {
        case unsupportedVersion(Int)

        var errorDescription: String? {
            switch self {
            case .unsupportedVersion(let v): "History file version \(v) is newer than this app understands."
            }
        }
    }

    static func encode(_ entries: [HistoryEntry]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(HistoryFile(version: currentVersion, entries: entries))
    }

    static func decode(_ data: Data) throws -> [HistoryEntry] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let file = try decoder.decode(HistoryFile.self, from: data)
        guard file.version <= currentVersion else { throw FormatError.unsupportedVersion(file.version) }
        return file.entries
    }
}
