import Foundation
import Testing
@testable import Twitch_Downloader

@Suite("BinaryLocator")
struct BinaryLocatorTests {
    let home = URL(fileURLWithPath: "/Users/me")
    let projectBin = URL(fileURLWithPath: "/Users/me/Dev/App/bin")

    func locator(executables: Set<String>) -> BinaryLocator {
        BinaryLocator(isExecutable: { executables.contains($0.path(percentEncoded: false)) },
                      projectBinDirectory: projectBin, homeDirectory: home)
    }

    @Test func settingsPathWins() {
        let l = locator(executables: ["/custom/TwitchDownloaderCLI", "/Users/me/Dev/App/bin/TwitchDownloaderCLI"])
        #expect(l.locate(.cli, settingsPath: "/custom/TwitchDownloaderCLI") == .found(URL(fileURLWithPath: "/custom/TwitchDownloaderCLI")))
    }

    @Test func settingsPathWithTildeIsExpanded() {
        let expanded = (("~/tools/TwitchDownloaderCLI") as NSString).expandingTildeInPath
        let l = locator(executables: [expanded])
        #expect(l.locate(.cli, settingsPath: "~/tools/TwitchDownloaderCLI").url?.path(percentEncoded: false) == expanded)
    }

    @Test func fallsBackToProjectBinForCLI() {
        let l = locator(executables: ["/Users/me/Dev/App/bin/TwitchDownloaderCLI", "/opt/homebrew/bin/TwitchDownloaderCLI"])
        #expect(l.locate(.cli, settingsPath: "").url == projectBin.appending(path: "TwitchDownloaderCLI"))
    }

    @Test func brokenSettingsPathFallsThrough() {
        let l = locator(executables: ["/opt/homebrew/bin/ffmpeg"])
        #expect(l.locate(.ffmpeg, settingsPath: "/gone/ffmpeg").url == URL(fileURLWithPath: "/opt/homebrew/bin/ffmpeg"))
    }

    @Test func ffmpegPrefersHomebrewOverProjectBin() {
        let l = locator(executables: ["/opt/homebrew/bin/ffmpeg", "/Users/me/Dev/App/bin/ffmpeg"])
        #expect(l.locate(.ffmpeg, settingsPath: nil).url == URL(fileURLWithPath: "/opt/homebrew/bin/ffmpeg"))
    }

    @Test func candidateOrder() {
        let l = locator(executables: [])
        #expect(l.candidates(for: .cli, settingsPath: "/custom/TwitchDownloaderCLI").map { $0.path(percentEncoded: false) } == [
            "/custom/TwitchDownloaderCLI",
            "/Users/me/Dev/App/bin/TwitchDownloaderCLI",
            "/Users/me/bin/TwitchDownloaderCLI",
            "/opt/homebrew/bin/TwitchDownloaderCLI",
            "/usr/local/bin/TwitchDownloaderCLI",
        ])
        #expect(l.candidates(for: .ffmpeg, settingsPath: nil).map { $0.path(percentEncoded: false) } == [
            "/opt/homebrew/bin/ffmpeg",
            "/usr/local/bin/ffmpeg",
            "/Users/me/Dev/App/bin/ffmpeg",
        ])
    }

    @Test func missingReportsEverywhereItLooked() throws {
        let result = locator(executables: []).locate(.ffmpeg, settingsPath: "/custom/ffmpeg")
        guard case .missing(.ffmpeg, let searched) = result else {
            Issue.record("expected missing, got \(result)")
            return
        }
        #expect(searched.count == 4)
        let problem = try #require(result.problem)
        #expect(problem.contains("ffmpeg not found"))
        #expect(problem.contains("brew install ffmpeg"))
        #expect(problem.contains("/custom/ffmpeg"))
    }

    /// `FileManager.isExecutableFile` is also true for folders (search permission), so a folder
    /// typed into Settings used to show a green "Using …" and then fail every launch.
    @Test func liveCheckAcceptsOnlyExecutableFiles() {
        #expect(BinaryLocator.isExecutableFile(URL(fileURLWithPath: "/bin/sh")))
        #expect(!BinaryLocator.isExecutableFile(URL(fileURLWithPath: "/bin")))
        #expect(!BinaryLocator.isExecutableFile(URL(fileURLWithPath: "/tmp")))
        #expect(!BinaryLocator.isExecutableFile(URL(fileURLWithPath: "/etc/hosts")))
        #expect(!BinaryLocator.isExecutableFile(URL(fileURLWithPath: "/nonexistent/TwitchDownloaderCLI")))
    }

    @Test func aFolderInSettingsFallsThroughToTheNextCandidate() {
        let live = BinaryLocator(isExecutable: BinaryLocator.isExecutableFile, projectBinDirectory: nil,
                                 homeDirectory: URL(fileURLWithPath: "/nonexistent-home"))
        // /bin is a folder: whatever the fallbacks find on this Mac, it's never the folder.
        #expect(live.locate(.cli, settingsPath: "/bin").url?.path(percentEncoded: false) != "/bin")
    }

    @Test func debugBuildPointsAtProjectBin() throws {
        // The app under test is a Debug build, so the project bin/ folder is derived from #filePath.
        let dir = try #require(BinaryLocator.defaultProjectBinDirectory)
        #expect(dir.lastPathComponent == "bin")
        #expect(FileManager.default.fileExists(atPath: dir.deletingLastPathComponent()
            .appending(path: "Twitch Downloader.xcodeproj").path(percentEncoded: false)))
    }
}

@Suite("InfoParser")
struct InfoParserTests {

    @Test func parsesClipFixture() throws {
        let info = try InfoParser.parseClip(Fixture.text("info-clip.stdout.txt"))
        #expect(info.title == "Breathtaking")
        #expect(info.channel == "XBOX")
        #expect(info.durationSeconds == 23)
        // Clip qualities report frameRate 0, so names are just "<height>p" (verified: `-q 720p` → 1280x720).
        #expect(info.qualities.map(\.name) == ["1080p", "720p", "480p", "360p"])
    }

    @Test func parsesVODFixture() throws {
        let info = try InfoParser.parseVOD(Fixture.text("info-vod.stdout.txt"))
        #expect(info.title == "E3 2019 Xbox Briefing - LIVE at 4pm ET / 1pm PT on 6/9/19")
        #expect(info.channel == "XBOX")
        #expect(info.durationSeconds == 7470)
        #expect(info.qualities.map(\.name) == ["1080p30", "720p30", "480p30", "360p30", "160p30", "audio"])
        #expect(info.qualities.first?.label == "1080p30 (Source)")
        #expect(info.qualities.last?.isAudioOnly == true)
        #expect(info.qualities.last?.choice == .audioOnly)
    }

    @Test func sixtyFPSNames() {
        let playlist = """
        #EXTM3U
        #EXT-X-MEDIA:TYPE=VIDEO,GROUP-ID="chunked",NAME="1080p60",AUTOSELECT=NO,DEFAULT=NO
        #EXT-X-STREAM-INF:BANDWIDTH=1,CODECS="avc1.64002A,mp4a.40.2",RESOLUTION=1920x1080,VIDEO="chunked",FRAME-RATE=60.000
        https://example/chunked/index-dvr.m3u8
        #EXT-X-MEDIA:TYPE=VIDEO,GROUP-ID="720p60",NAME="720p60",AUTOSELECT=YES,DEFAULT=YES
        #EXT-X-STREAM-INF:BANDWIDTH=1,RESOLUTION=1280x720,VIDEO="720p60",FRAME-RATE=59.940
        https://example/720p60/index-dvr.m3u8
        """
        #expect(InfoParser.playlistQualities(playlist).map(\.name) == ["1080p60", "720p60"])
    }

    @Test func quotedAttributeCommas() {
        let attrs = InfoParser.attributes(#"#EXT-X-STREAM-INF:BANDWIDTH=5,CODECS="avc1.4D4028,mp4a.40.2",RESOLUTION=1920x1080"#)
        #expect(attrs["CODECS"] == "avc1.4D4028,mp4a.40.2")
        #expect(attrs["RESOLUTION"] == "1920x1080")
    }

    @Test func missingClipIsNotFound() {
        #expect(throws: InfoParserError.notFound("Clip")) {
            try InfoParser.parseClip(#"{"data":{"clip":null},"extensions":{}}"#)
        }
        #expect(throws: InfoParserError.notFound("VOD")) {
            try InfoParser.parseVOD(#"{"data":{"video":null}}"#)
        }
    }

    @Test func garbageIsMalformed() {
        #expect(throws: InfoParserError.malformed) { try InfoParser.parseClip("[ERROR] - nope") }
    }

    // MARK: InfoFetcher with the fake runner

    @Test func fetcherParsesFixtureOutput() async throws {
        let runner = FakeCommandRunner(.events(try Fixture.events("info-vod")))
        let info = try await InfoFetcher(runner: runner).fetch(.vod("436785577"), cliURL: URL(fileURLWithPath: "/bin/cli"))
        #expect(info.durationSeconds == 7470)
        #expect(runner.requests.first?.arguments == CLIArgumentBuilder.info(id: "436785577"))
    }

    @Test func fetcherMapsCrashToFriendlyError() async throws {
        let runner = FakeCommandRunner(.events(try Fixture.events("info-dead")))
        await #expect(throws: InfoFetchError.crashed) {
            try await InfoFetcher(runner: runner).fetch(.clip("NurturingCalmHamburgerVoHiYo"), cliURL: URL(fileURLWithPath: "/bin/cli"))
        }
    }

    @Test func fetcherSurfacesCLIErrorLine() async {
        let runner = FakeCommandRunner(.events([.stdout("[ERROR] - Unable to parse Video ID/URL."), .exited(1)]))
        await #expect(throws: InfoFetchError.cliError("Unable to parse Video ID/URL.")) {
            try await InfoFetcher(runner: runner).fetch(.vod("1"), cliURL: URL(fileURLWithPath: "/bin/cli"))
        }
    }
}
