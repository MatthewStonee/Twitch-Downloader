import Foundation

/// Stand-in for the CLI in UI-test mode: answers `info` with canned JSON and fakes a
/// short download. Never touches the network or the disk.
nonisolated struct StubCommandRunner: CommandRunner {

    func run(_ request: CommandRequest) -> AsyncThrowingStream<CommandEvent, Error> {
        AsyncThrowingStream { continuation in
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
                continuation.yield(.exited(0))
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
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
