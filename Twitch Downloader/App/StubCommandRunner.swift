import Foundation

/// Stand-in for the CLI in UI-test mode: answers `info` with canned JSON and fakes a
/// short download. Never touches the network or the disk: a successful download "writes" its
/// `--output` into `files`, which the queue uses in UI-test mode (it requires a non-empty file
/// before a job counts as done).
///
/// It also stands in for ffmpeg's compress step (recognised by `-progress`): a fake input dump
/// and progress, then an output half the input's size, so the rows read "50% smaller". It holds
/// at 40% for a few seconds, so UI tests can see the Compressing phase; with the launch
/// environment `TD_STUB_COMPRESSION=hold` it holds there until cancelled. Stopping it takes a
/// few seconds too, with one more progress block on the way, like ffmpeg finishing its file
/// after SIGTERM (exit 255).
nonisolated struct StubCommandRunner: CommandRunner {
    private let running = StubRuns()
    private let compressionMode = ProcessInfo.processInfo.environment["TD_STUB_COMPRESSION"]
    var files: InMemoryJobFiles?

    /// Like a CLI that exits on SIGTERM: ends the run with the shell-style 143.
    func terminate(_ requestID: UUID) {
        running.stop(requestID)
    }

    func terminateAll(timeout: TimeInterval) {
        running.stopAll()
    }

    /// What a stub download "weighs": a 1080p VOD of about 2½ hours.
    static let downloadSize = 6_200_000_000

    func run(_ request: CommandRequest) -> AsyncThrowingStream<CommandEvent, Error> {
        let running = running
        let files = files
        let compressionMode = compressionMode
        let isCompress = request.arguments.contains("-progress")
        let output = request.arguments.firstIndex(of: "--output").map { URL(fileURLWithPath: request.arguments[$0 + 1]) }
        return AsyncThrowingStream { continuation in
            let task = Task {
                if isCompress {
                    if compressionMode == "fail" {
                        continuation.yield(.stderr("Error encoding the test video."))
                        continuation.yield(.exited(1))
                        continuation.finish()
                    } else {
                        await Self.fakeCompress(request, files: files, holds: compressionMode == "hold",
                                                continuation: continuation)
                    }
                    return
                }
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
                if let output { files?.write(output, size: Self.downloadSize) }
                continuation.yield(.exited(0))
                continuation.finish()
            }
            running.add(request.id) {
                task.cancel()
                guard isCompress else {
                    continuation.yield(.exited(143))
                    continuation.finish()
                    return
                }
                // ffmpeg on SIGTERM: a last progress block, then it finishes the file and exits 255.
                Task {
                    try? await Task.sleep(for: .milliseconds(300))
                    continuation.yield(.stdout("out_time_us=\(3 * Self.compressStep)"))
                    continuation.yield(.stdout("speed=6.1x"))
                    continuation.yield(.stdout("progress=end"))
                    try? await Task.sleep(for: .seconds(3))
                    continuation.yield(.exited(255))
                    continuation.finish()
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
                running.remove(request.id)
            }
        }
    }

    /// A fifth of the fake input's 2:04:30, in microseconds.
    private static let compressStep = 1_494_000_000
    /// Real progress rarely lands on a whole percent: the hold is at 40.37%, which the row and
    /// the activity strip must both show as "40%". The last report passes the duration, as
    /// ffmpeg's can.
    private static let compressOffset = 27_600_000

    /// ffmpeg: the input dump, five progress reports (holding at 40%), then the output at half
    /// the input's size.
    private static func fakeCompress(_ request: CommandRequest, files: InMemoryJobFiles?, holds: Bool,
                                     continuation: AsyncThrowingStream<CommandEvent, Error>.Continuation) async {
        let input = request.arguments.firstIndex(of: "-i").map { URL(fileURLWithPath: request.arguments[$0 + 1]) }
        let output = request.arguments.last.map { URL(fileURLWithPath: $0) }
        continuation.yield(.stderr("  Duration: 02:04:30.00, start: 0.000000, bitrate: 6000 kb/s"))
        for step in 1...5 {
            try? await Task.sleep(for: step == 3 ? .seconds(holds ? 3_600 : 4) : .milliseconds(150))
            if Task.isCancelled { return }
            continuation.yield(.stdout("out_time_us=\(step * compressStep + compressOffset)"))
            continuation.yield(.stdout("speed=6.1x"))
            continuation.yield(.stdout(step == 5 ? "progress=end" : "progress=continue"))
        }
        if let input, let output, let files {
            files.write(output, size: max((files.jobFiles.size(input) ?? 2) / 2, 1))
        }
        continuation.yield(.exited(0))
        continuation.finish()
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
    #EXT-X-MEDIA:TYPE=VIDEO,GROUP-ID="720p30",NAME="720p",AUTOSELECT=YES,DEFAULT=YES
    #EXT-X-STREAM-INF:BANDWIDTH=1,RESOLUTION=1280x720,VIDEO="720p30",FRAME-RATE=30.000
    https://example.invalid/720p30/index-dvr.m3u8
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
