import Foundation
import Testing
@testable import Twitch_Downloader

@Suite("CLIArgumentBuilder")
struct CLIArgumentBuilderTests {
    let ffmpeg = URL(fileURLWithPath: "/opt/homebrew/bin/ffmpeg")
    let movies = URL(fileURLWithPath: "/Users/me/Movies")

    // MARK: Clip

    @Test func clipWithDefaults() {
        let options = ClipDownloadOptions(clipSlug: "BashfulHelpfulSalamanderPrimeMe",
                                          outputURL: movies.appending(path: "clip.mp4"))
        #expect(CLIArgumentBuilder.clipDownload(options, ffmpegURL: ffmpeg, collision: .rename) == [
            "clipdownload", "--id", "BashfulHelpfulSalamanderPrimeMe",
            "--output", "/Users/me/Movies/clip.mp4",
            "--ffmpeg-path", "/opt/homebrew/bin/ffmpeg",
            "--collision", "Rename", "--banner=false",
        ])
    }

    @Test func clipWithQualityAndOverwrite() {
        let options = ClipDownloadOptions(clipSlug: "Slug", outputURL: movies.appending(path: "a.mp4"),
                                          quality: .named("720p"))
        #expect(CLIArgumentBuilder.clipDownload(options, ffmpegURL: ffmpeg, collision: .overwrite) == [
            "clipdownload", "--id", "Slug", "--output", "/Users/me/Movies/a.mp4",
            "--quality", "720p",
            "--ffmpeg-path", "/opt/homebrew/bin/ffmpeg",
            "--collision", "Overwrite", "--banner=false",
        ])
    }

    @Test func pathsWithSpacesStayOneArgument() {
        let options = ClipDownloadOptions(clipSlug: "Slug",
                                          outputURL: URL(fileURLWithPath: "/Users/me/My Clips/clip (1).mp4"))
        let args = CLIArgumentBuilder.clipDownload(options, ffmpegURL: nil, collision: .rename)
        #expect(args.contains("/Users/me/My Clips/clip (1).mp4"))
        #expect(!args.contains("--ffmpeg-path"))
    }

    // MARK: VOD

    @Test func vodWithDefaults() {
        let options = VideoDownloadOptions(videoID: "436785577", outputURL: movies.appending(path: "vod.mp4"))
        #expect(CLIArgumentBuilder.videoDownload(options, ffmpegURL: ffmpeg, collision: .rename) == [
            "videodownload", "--id", "436785577", "--output", "/Users/me/Movies/vod.mp4",
            "--ffmpeg-path", "/opt/homebrew/bin/ffmpeg",
            "--collision", "Rename", "--banner=false",
        ])
    }

    @Test func vodWithQualityAndTrim() {
        let options = VideoDownloadOptions(videoID: "436785577", outputURL: movies.appending(path: "vod.mp4"),
                                           quality: .named("1080p30"), trimStart: 60, trimEnd: 3723.5)
        #expect(CLIArgumentBuilder.videoDownload(options, ffmpegURL: ffmpeg, collision: .rename) == [
            "videodownload", "--id", "436785577", "--output", "/Users/me/Movies/vod.mp4",
            "--quality", "1080p30",
            "--beginning", "60s", "--ending", "3723500ms",
            "--ffmpeg-path", "/opt/homebrew/bin/ffmpeg",
            "--collision", "Rename", "--banner=false",
        ])
    }

    @Test func vodWithOnlyEndTrimAndKeywordQualities() {
        var options = VideoDownloadOptions(videoID: "1", outputURL: movies.appending(path: "a.m4a"),
                                           quality: .audioOnly, trimEnd: 90)
        var args = CLIArgumentBuilder.videoDownload(options, ffmpegURL: ffmpeg, collision: .rename)
        #expect(args.contains(["--quality", "audio"]))
        #expect(args.contains(["--ending", "90s"]))
        #expect(!args.contains("--beginning"))

        options.quality = .worst
        args = CLIArgumentBuilder.videoDownload(options, ffmpegURL: ffmpeg, collision: .rename)
        #expect(args.contains(["--quality", "worst"]))
    }

    @Test func vodTempPathGoesBeforeFFmpeg() {
        let options = VideoDownloadOptions(videoID: "1", outputURL: movies.appending(path: "v.mp4"))
        let temp = URL(fileURLWithPath: "/tmp/jobs/ABC", isDirectory: true)
        #expect(CLIArgumentBuilder.arguments(for: .video(options), ffmpegURL: ffmpeg, collision: .rename,
                                             tempDirectory: temp) == [
            "videodownload", "--id", "1", "--output", "/Users/me/Movies/v.mp4",
            "--temp-path", "/tmp/jobs/ABC/",
            "--ffmpeg-path", "/opt/homebrew/bin/ffmpeg",
            "--collision", "Rename", "--banner=false",
        ])
    }

    @Test func vodThreadsFollowTrim() {
        let options = VideoDownloadOptions(videoID: "1", outputURL: movies.appending(path: "v.mp4"), trimStart: 30)
        let temp = URL(fileURLWithPath: "/tmp/jobs/ABC", isDirectory: true)
        #expect(CLIArgumentBuilder.arguments(for: .video(options), ffmpegURL: ffmpeg, collision: .rename,
                                             tempDirectory: temp, threads: 8) == [
            "videodownload", "--id", "1", "--output", "/Users/me/Movies/v.mp4",
            "--beginning", "30s",
            "--threads", "8",
            "--temp-path", "/tmp/jobs/ABC/",
            "--ffmpeg-path", "/opt/homebrew/bin/ffmpeg",
            "--collision", "Rename", "--banner=false",
        ])
    }

    /// clipdownload has no --threads (v1.56.5), and chatrender isn't a download.
    @Test func clipsAndRendersNeverGetThreads() {
        let out = movies.appending(path: "x.mp4")
        let others: [JobOptions] = [
            .clip(.init(clipSlug: "S", outputURL: out)),
            .chatRender(.init(inputURL: movies.appending(path: "c.json"), outputURL: out)),
        ]
        for options in others {
            #expect(!CLIArgumentBuilder.arguments(for: options, ffmpegURL: ffmpeg, collision: .rename, threads: 8)
                .contains("--threads"))
        }
    }

    // MARK: Chat download

    @Test func chatDownloadJSONWithEmbeds() {
        let options = ChatDownloadOptions(id: "436785577", outputURL: movies.appending(path: "chat.json"),
                                          embedImages: true)
        #expect(CLIArgumentBuilder.chatDownload(options, collision: .rename) == [
            "chatdownload", "--id", "436785577", "--output", "/Users/me/Movies/chat.json",
            "--embed-images",
            "--collision", "Rename", "--banner=false",
        ])
    }

    @Test func chatDownloadTextWithTrimHasNoFFmpeg() {
        let options = ChatDownloadOptions(id: "Slug", outputURL: movies.appending(path: "chat.txt"),
                                          trimStart: 0, trimEnd: 120)
        let args = CLIArgumentBuilder.arguments(for: .chatDownload(options), ffmpegURL: ffmpeg, collision: .overwrite)
        #expect(args == [
            "chatdownload", "--id", "Slug", "--output", "/Users/me/Movies/chat.txt",
            "--beginning", "0s", "--ending", "120s",
            "--collision", "Overwrite", "--banner=false",
        ])
    }

    @Test func chatDownloadThreads() {
        let options = ChatDownloadOptions(id: "1", outputURL: movies.appending(path: "c.json"), embedImages: true)
        #expect(CLIArgumentBuilder.arguments(for: .chatDownload(options), ffmpegURL: nil, collision: .rename,
                                             threads: 8) == [
            "chatdownload", "--id", "1", "--output", "/Users/me/Movies/c.json",
            "--threads", "8", "--embed-images",
            "--collision", "Rename", "--banner=false",
        ])
    }

    // MARK: Chat render

    @Test func chatRenderUsesLongFormDimensions() {
        let options = ChatRenderOptions(inputURL: movies.appending(path: "chat.json"),
                                        outputURL: movies.appending(path: "chat.mp4"),
                                        width: 720, height: 1440, framerate: 60, fontSize: 24,
                                        backgroundColor: "#80112233")
        #expect(CLIArgumentBuilder.chatRender(options, ffmpegURL: ffmpeg, collision: .rename) == [
            "chatrender", "--input", "/Users/me/Movies/chat.json", "--output", "/Users/me/Movies/chat.mp4",
            "--chat-width", "720", "--chat-height", "1440",
            "--framerate", "60", "--font-size", "24",
            "--background-color", "#80112233",
            "--ffmpeg-path", "/opt/homebrew/bin/ffmpeg",
            "--collision", "Rename", "--banner=false",
        ])
        // `-h` means --chat-height in chatrender; never emit short flags.
        #expect(!CLIArgumentBuilder.chatRender(options, ffmpegURL: ffmpeg, collision: .rename).contains("-h"))
    }

    // MARK: Info + dispatch

    @Test func infoArguments() {
        #expect(CLIArgumentBuilder.info(id: "436785577") == [
            "info", "--id", "436785577", "--format", "Raw", "--banner=false", "--log-level", "Error",
        ])
    }

    @Test func everyVerbAlwaysSetsCollisionAndBanner() {
        let out = movies.appending(path: "x.mp4")
        let all: [JobOptions] = [
            .clip(.init(clipSlug: "S", outputURL: out)),
            .video(.init(videoID: "1", outputURL: out)),
            .chatDownload(.init(id: "1", outputURL: movies.appending(path: "c.json"))),
            .chatRender(.init(inputURL: movies.appending(path: "c.json"), outputURL: out)),
        ]
        for options in all {
            let args = CLIArgumentBuilder.arguments(for: options, ffmpegURL: ffmpeg, collision: .rename)
            #expect(args.suffix(3) == ["--collision", "Rename", "--banner=false"])
        }
    }
}

@Suite("CommandRequest.displayString")
struct DisplayStringTests {

    func display(_ arguments: [String], executable: String = "/bin/cli") -> String {
        CommandRequest(executableURL: URL(fileURLWithPath: executable), arguments: arguments).displayString
    }

    @Test func plainArgumentsStayBare() {
        #expect(display(["clipdownload", "--id", "Slug-a_B", "--output", "/tmp/out/clip.mp4", "--banner=false",
                         "--quality", "1080p60", "--ffmpeg-path", "/opt/homebrew/bin/ffmpeg"])
                == "/bin/cli clipdownload --id Slug-a_B --output /tmp/out/clip.mp4 --banner=false --quality 1080p60 --ffmpeg-path /opt/homebrew/bin/ffmpeg")
    }

    @Test(arguments: [
        ("/tmp/Q&A.mp4", "'/tmp/Q&A.mp4'"),
        ("#111111", "'#111111'"),
        ("/tmp/clip[HQ].mp4", "'/tmp/clip[HQ].mp4'"),
        ("/tmp/$HOME.mp4", "'/tmp/$HOME.mp4'"),
        ("a b", "'a b'"),
        ("it's", #"'it'\''s'"#),
        ("", "''"),
    ])
    func shellSpecialArgumentsAreQuoted(_ argument: String, _ expected: String) {
        #expect(display([argument]) == "/bin/cli \(expected)")
    }

    /// The copied text must give a shell back exactly the arguments the app ran.
    @Test(arguments: ["/bin/sh", "/bin/zsh"])
    func roundTripsThroughARealShell(_ shell: String) throws {
        let arguments = ["%s\n", "Q&A", "#111111", "a b", "it's", "[HQ]", "$HOME", "`date`", "*", "x;y", "(1)", "~", "naïve 😀"]
        let process = Process()
        process.executableURL = URL(fileURLWithPath: shell)
        process.arguments = ["-c", display(arguments, executable: "/usr/bin/printf")]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        process.waitUntilExit()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        #expect(output == arguments.dropFirst().joined(separator: "\n") + "\n")
    }
}
