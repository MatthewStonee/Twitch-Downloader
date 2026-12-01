import Foundation

/// The file operations `JobQueue` performs, injectable so tests can use an in-memory fake.
nonisolated struct JobFiles: Sendable {
    var exists: @Sendable (URL) -> Bool
    /// Size in bytes, or nil if there's no such file.
    var size: @Sendable (URL) -> Int?
    var createDirectory: @Sendable (URL) throws -> Void
    /// Fails if `to` already exists.
    var move: @Sendable (_ from: URL, _ to: URL) throws -> Void
    /// Puts `replacement` in place of the existing `original` (one rename on the same volume).
    var replace: @Sendable (_ original: URL, _ replacement: URL) throws -> Void
    var remove: @Sendable (URL) throws -> Void

    static let live = JobFiles(
        exists: { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) },
        size: { url in
            (try? FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false)))?[.size] as? Int
        },
        createDirectory: { try FileManager.default.createDirectory(at: $0, withIntermediateDirectories: true) },
        move: { try FileManager.default.moveItem(at: $0, to: $1) },
        replace: { _ = try FileManager.default.replaceItemAt($0, withItemAt: $1) },
        remove: { try FileManager.default.removeItem(at: $0) }
    )
}
