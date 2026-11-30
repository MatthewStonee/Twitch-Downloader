import Foundation

/// In-memory stand-in for the file operations `JobQueue` performs.
final class FakeFileSystem: @unchecked Sendable {
    private let lock = NSLock()
    private var _files: Set<String>
    private var _created: [String] = []
    private var _removed: [String] = []

    init(files: Set<String> = []) { _files = files }

    var created: [String] { lock.withLock { _created } }
    var removed: [String] { lock.withLock { _removed } }

    func add(_ path: String) { lock.withLock { _ = _files.insert(path) } }

    func exists(_ url: URL) -> Bool {
        lock.withLock { _files.contains(url.path(percentEncoded: false)) }
    }

    func createDirectory(_ url: URL) {
        lock.withLock { _created.append(url.path(percentEncoded: false)) }
    }

    func remove(_ url: URL) throws {
        let path = url.path(percentEncoded: false)
        lock.withLock {
            _removed.append(path)
            _files.remove(path)
        }
    }
}
