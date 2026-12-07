import Foundation
import Testing
@testable import Twitch_Downloader

/// Real TwitchDownloaderCLI 1.56.5 output, captured byte-for-byte (including `\r`)
/// with stdout/stderr redirected to files. IPs and tokens are scrubbed.
///
/// Captured with clip `BashfulHelpfulSalamanderPrimeMe` and VOD `436785577`. The `ffmpeg-*`
/// captures are Homebrew ffmpeg 9.1 running the app's compress step on that VOD sample.
enum Fixture {

    /// Exit codes observed when the fixtures were captured.
    static let exitCodes: [String: Int32] = [
        "clipdownload": 0, "clipdownload-rename": 0, "clipdownload-exists": 1,
        "clipdownload-badid": 1, "clipdownload-dead": 134, "clipdownload-noffmpeg": 1,
        "videodownload": 0, "videodownload-audio": 0,
        "chatdownload": 0, "chatdownload-txt": 0, "chatdownload-html": 0,
        "chatrender": 0,
        "info-clip": 0, "info-vod": 0, "info-dead": 134,
        "ffmpeg-compress": 0, "ffmpeg-compress-missing": 254,
    ]

    static func data(_ fileName: String) throws -> Data {
        let url = try #require(url(fileName), "Missing fixture \(fileName)")
        return try Data(contentsOf: url)
    }

    static func text(_ fileName: String) throws -> String {
        String(decoding: try data(fileName), as: UTF8.self)
    }

    /// Lines exactly as `ProcessCommandRunner` would deliver them.
    static func lines(_ fileName: String) throws -> [String] {
        var splitter = LineSplitter()
        return splitter.append(try data(fileName)) + splitter.finish()
    }

    /// The full event stream for a capture: stdout lines, stderr lines, then the exit.
    /// `stderrFirst` puts stderr first, the order ffmpeg's input dump really arrives in.
    static func events(_ name: String, stderrFirst: Bool = false) throws -> [CommandEvent] {
        var stdout: [CommandEvent] = []
        var stderr: [CommandEvent] = []
        // An empty capture isn't kept (the sanitizer skips it), e.g. ffmpeg's stdout on a bad input.
        if url("\(name).stdout.txt") != nil { stdout = try lines("\(name).stdout.txt").map(CommandEvent.stdout) }
        if url("\(name).stderr.txt") != nil { stderr = try lines("\(name).stderr.txt").map(CommandEvent.stderr) }
        #expect(!stdout.isEmpty || !stderr.isEmpty, "Missing fixture \(name)")
        return (stderrFirst ? stderr + stdout : stdout + stderr) + [.exited(try #require(exitCodes[name]))]
    }

    private static func url(_ fileName: String) -> URL? {
        let bundle = Bundle(for: BundleToken.self)
        let base = (fileName as NSString).deletingPathExtension
        let ext = (fileName as NSString).pathExtension
        if let url = bundle.url(forResource: base, withExtension: ext)
            ?? bundle.url(forResource: base, withExtension: ext, subdirectory: "Fixtures") {
            return url
        }
        // Fallback: read straight from the source tree.
        let source = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Fixtures").appending(path: fileName)
        return FileManager.default.fileExists(atPath: source.path(percentEncoded: false)) ? source : nil
    }

    private final class BundleToken {}
}

/// Polls `condition` on the main actor until it's true or the timeout passes.
@MainActor
func eventually(timeout: Duration = .seconds(3), _ condition: () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return condition()
}
