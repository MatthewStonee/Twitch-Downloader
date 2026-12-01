import Foundation

/// UI-test mode's stand-in for the disk: `StubCommandRunner` "writes" its `--output` here like
/// the real CLI would, and the queue checks and moves files here. Never touches real files.
nonisolated final class InMemoryJobFiles: @unchecked Sendable {
    private let lock = NSLock()
    /// Path → size in bytes.
    private var sizes: [String: Int] = [:]

    func write(_ url: URL, size: Int = 1) {
        lock.withLock { sizes[Self.key(url)] = size }
    }

    var jobFiles: JobFiles {
        JobFiles(
            exists: { [self] url in lock.withLock { sizes[Self.key(url)] != nil } },
            size: { [self] url in lock.withLock { sizes[Self.key(url)] } },
            createDirectory: { _ in },
            move: { [self] from, to in try lock.withLock {
                guard let size = sizes[Self.key(from)], sizes[Self.key(to)] == nil else { throw CocoaError(.fileWriteFileExists) }
                sizes[Self.key(from)] = nil
                sizes[Self.key(to)] = size
            } },
            replace: { [self] original, replacement in try lock.withLock {
                guard let size = sizes[Self.key(replacement)] else { throw CocoaError(.fileNoSuchFile) }
                sizes[Self.key(replacement)] = nil
                sizes[Self.key(original)] = size
            } },
            remove: { [self] url in lock.withLock { sizes[Self.key(url)] = nil } }
        )
    }

    private static func key(_ url: URL) -> String { url.path(percentEncoded: false) }
}
