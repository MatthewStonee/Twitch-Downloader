import Foundation
@testable import Twitch_Downloader

/// In-memory stand-in for the file operations `JobQueue` performs.
final class FakeFileSystem: @unchecked Sendable {
    struct FakeError: Error {}
    /// What a blocked path throws, like a file another app holds open or a read-only folder.
    struct Locked: LocalizedError {
        var errorDescription: String? { "the file is locked" }
    }

    private let lock = NSLock()
    /// Path → size in bytes.
    private var _files: [String: Int]
    private var _created: [String] = []
    private var _removed: [String] = []
    private var _moved: [String] = []
    private var _replaced: [String] = []
    private var _blocked: Set<String> = []

    init(files: Set<String> = []) { _files = Dictionary(uniqueKeysWithValues: files.map { ($0, 1) }) }

    var created: [String] { lock.withLock { _created } }
    var removed: [String] { lock.withLock { _removed } }
    /// "from → to" for every move.
    var moved: [String] { lock.withLock { _moved } }
    /// Originals that `replace` swapped out.
    var replaced: [String] { lock.withLock { _replaced } }
    var files: [String] { lock.withLock { _files.keys.sorted() } }

    func add(_ path: String, size: Int = 1) { lock.withLock { _files[path] = size } }

    /// Makes every operation on `path` throw `Locked`: removing it, moving it or onto it, and
    /// replacing it. `unblock` frees it again, so a retry can succeed.
    func block(_ path: String) { lock.withLock { _ = _blocked.insert(path) } }
    func unblock(_ path: String) { lock.withLock { _ = _blocked.remove(path) } }

    func exists(_ url: URL) -> Bool {
        lock.withLock { _files[path(url)] != nil }
    }

    func size(_ url: URL) -> Int? {
        lock.withLock { _files[path(url)] }
    }

    func createDirectory(_ url: URL) {
        lock.withLock { _created.append(path(url)) }
    }

    func move(_ from: URL, _ to: URL) throws {
        try lock.withLock {
            guard !_blocked.contains(path(from)), !_blocked.contains(path(to)) else { throw Locked() }
            guard let size = _files[path(from)], _files[path(to)] == nil else { throw FakeError() }
            _files[path(from)] = nil
            _files[path(to)] = size
            _moved.append("\(path(from)) → \(path(to))")
        }
    }

    func replace(_ original: URL, _ replacement: URL) throws {
        try lock.withLock {
            guard !_blocked.contains(path(original)), !_blocked.contains(path(replacement)) else { throw Locked() }
            guard _files[path(original)] != nil, let size = _files[path(replacement)] else { throw FakeError() }
            _files[path(replacement)] = nil
            _files[path(original)] = size
            _replaced.append(path(original))
        }
    }

    func remove(_ url: URL) throws {
        try lock.withLock {
            guard !_blocked.contains(path(url)) else { throw Locked() }
            _removed.append(path(url))
            _files[path(url)] = nil
        }
    }

    var jobFiles: JobFiles {
        JobFiles(exists: { [self] in exists($0) }, size: { [self] in size($0) },
                 createDirectory: { [self] in createDirectory($0) },
                 move: { [self] in try move($0, $1) }, replace: { [self] in try replace($0, $1) },
                 remove: { [self] in try remove($0) })
    }

    private func path(_ url: URL) -> String { url.path(percentEncoded: false) }
}
