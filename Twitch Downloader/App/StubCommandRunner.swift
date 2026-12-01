import Foundation

/// Stand-in for the CLI in UI-test mode: answers `info` with canned JSON and fakes a
/// short download. Never touches the network or the disk: a successful download "writes" its
/// `--output` into `files`, which the queue uses in UI-test mode (it requires a non-empty file
/// before a job counts as done).
nonisolated struct StubCommandRunner: CommandRunner {
    private let running = StubRuns()
    var files: InMemoryJobFiles?

    /// Like a CLI that exits on SIGTERM: ends the run with the shell-style 143.
    func terminate(_ requestID: UUID) {
        running.stop(requestID)
    }

    func terminateAll(timeout: TimeInterval) {
        running.stopAll()
    }

    func run(_ request: CommandRequest) -> AsyncThrowingStream<CommandEvent, Error> {
        let running = running
        let files = files
        let output = request.arguments.firstIndex(of: "--output").map { URL(fileURLWithPath: request.arguments[$0 + 1]) }
        return AsyncThrowingStream { continuation in
            let task = Task {
                if request.arguments.first == "info" {
                    let isVOD = request.arguments.dropFirst(2).first?.allSatisfy(\.isNumber) ?? false
                    for line in (isVOD ? Self.vodInfo : Self.clipInfo).split(separator: "\n") {
                        continuation.yield(.stdout(String(line)))
                    }
                    continuation.yield(.exited(0))
                    continuation.finish()
                    return
                }
                if request.arguments.contains("UnavailableTestClip") {
                    continuation.yield(.stdout("[ERROR] - This test clip is unavailable."))
                    continuation.yield(.exited(1))
                    continuation.finish()
                    return
                }
                // Hold one real progress phase long enough for keyboard and AX checks.
                if request.arguments.contains("SlowTestClip") {
                    continuation.yield(.stdout("[STATUS] - Downloading 62%"))
                    try? await Task.sleep(for: .seconds(4))
                } else {
                    for percent in stride(from: 0, through: 100, by: 10) {
                        try? await Task.sleep(for: .milliseconds(150))
                        if Task.isCancelled { return }
                        continuation.yield(.stdout("[STATUS] - Downloading \(percent)%"))
                    }
                }
                if Task.isCancelled { return }
                if let output { files?.write(output) }
                continuation.yield(.exited(0))
                continuation.finish()
            }
            running.add(request.id) {
                task.cancel()
                continuation.yield(.exited(143))
                continuation.finish()
            }
            continuation.onTermination = { _ in
                task.cancel()
                running.remove(request.id)
            }
        }
    }

    static let clipInfo = #"""
    {"data":{"clip":{"title":"UI Test Clip","durationSeconds":23,"broadcaster":{"displayName":"Tester"},"assets":[{"videoQualities":[{"quality":"1080","frameRate":60},{"quality":"720","frameRate":30}]}]}}}
    """#

    static let vodInfo = #"""
    {"data":{"video":{"title":"Xbox E3 2019 Briefing","lengthSeconds":7470,"owner":{"displayName":"Xbox"}}}}
    null
    #EXTM3U
    #EXT-X-MEDIA:TYPE=VIDEO,GROUP-ID="chunked",NAME="1080p60",AUTOSELECT=NO,DEFAULT=NO
    #EXT-X-STREAM-INF:BANDWIDTH=1,RESOLUTION=1920x1080,VIDEO="chunked",FRAME-RATE=60.000
    https://example.invalid/chunked/index-dvr.m3u8
    #EXT-X-MEDIA:TYPE=VIDEO,GROUP-ID="audio_only",NAME="Audio Only",AUTOSELECT=NO,DEFAULT=NO
    #EXT-X-STREAM-INF:BANDWIDTH=1,CODECS="mp4a.40.2",VIDEO="audio_only"
    https://example.invalid/audio_only/index-dvr.m3u8
    """#
}

/// The stub's runs that `terminate` can still stop.
nonisolated private final class StubRuns: @unchecked Sendable {
    private let lock = NSLock()
    private var stoppers: [UUID: @Sendable () -> Void] = [:]

    func add(_ id: UUID, stop: @escaping @Sendable () -> Void) { lock.withLock { stoppers[id] = stop } }
    func remove(_ id: UUID) { lock.withLock { stoppers[id] = nil } }

    func stop(_ id: UUID) {
        let stop = lock.withLock { stoppers.removeValue(forKey: id) }
        stop?()
    }

    func stopAll() {
        let all = lock.withLock { () -> [@Sendable () -> Void] in
            defer { stoppers.removeAll() }
            return Array(stoppers.values)
        }
        all.forEach { $0() }
    }
}
