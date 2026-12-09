import Foundation
import Testing
@testable import Twitch_Downloader

@Suite("TwitchID")
struct TwitchIDTests {

    @Test(arguments: [
        ("436785577", TwitchID.vod("436785577")),
        ("  436785577 \n", .vod("436785577")),
        ("https://www.twitch.tv/videos/436785577", .vod("436785577")),
        ("twitch.tv/videos/436785577?t=1h2m3s", .vod("436785577")),
        ("https://m.twitch.tv/videos/436785577", .vod("436785577")),
        ("https://www.twitch.tv/xbox/v/436785577", .vod("436785577")),
        ("BashfulHelpfulSalamanderPrimeMe", .clip("BashfulHelpfulSalamanderPrimeMe")),
        ("https://clips.twitch.tv/BashfulHelpfulSalamanderPrimeMe", .clip("BashfulHelpfulSalamanderPrimeMe")),
        ("https://www.twitch.tv/xbox/clip/BashfulHelpfulSalamanderPrimeMe?filter=clips", .clip("BashfulHelpfulSalamanderPrimeMe")),
        ("https://clips.twitch.tv/embed?clip=BashfulHelpfulSalamanderPrimeMe&parent=x", .clip("BashfulHelpfulSalamanderPrimeMe")),
        ("https://www.twitch.tv/chan/clip/SlugName-AbC123_xyz", .clip("SlugName-AbC123_xyz")),
    ])
    func parsesValidInput(_ input: String, _ expected: TwitchID) {
        #expect(TwitchID.parse(input) == expected)
    }

    @Test(arguments: [
        "",
        "   ",
        "not a url!!",
        "https://youtube.com/watch?v=abc",
        "https://www.twitch.tv/xbox",
        "https://www.twitch.tv/videos/",
        "https://www.twitch.tv/videos/abc",
        "https://clips.twitch.tv/",
        "ftp://twitch.tv/videos/1",
        "ab",
    ])
    func rejectsBadInput(_ input: String) {
        #expect(TwitchID.parse(input) == nil)
    }
}

@Suite("TimeCode")
struct TimeCodeTests {

    @Test(arguments: [
        ("90", 90.0), ("12.5", 12.5), ("0", 0),
        ("1:30", 90), ("0:01:40", 100), ("1:02:03", 3723), ("10:00:00", 36000), ("1:02:03.5", 3723.5),
        ("90s", 90), ("2m", 120), ("1h", 3600), ("1h2m3s", 3723), ("500ms", 0.5), (" 1m30s ", 90),
    ])
    func parses(_ text: String, _ seconds: Double) {
        #expect(TimeCode.parse(text) == seconds)
    }

    @Test(arguments: ["", "abc", "-5", "1:60", "1:60:00", "1:2:3:4", ":30", "1:", "5x", "h", "1h2", "1.2.3"])
    func rejects(_ text: String) {
        #expect(TimeCode.parse(text) == nil)
    }

    @Test func formats() {
        #expect(TimeCode.format(75) == "1:15")
        #expect(TimeCode.format(3723) == "1:02:03")
        #expect(TimeCode.format(7470) == "2:04:30")
    }

    @Test func cliArgument() {
        #expect(TimeCode.cliArgument(60) == "60s")
        #expect(TimeCode.cliArgument(0) == "0s")
        // Fractions go as whole milliseconds: no decimal separator for the CLI to misread.
        #expect(TimeCode.cliArgument(12.5) == "12500ms")
        #expect(TimeCode.cliArgument(0.5) == "500ms")
        #expect(TimeCode.cliArgument(3723.25) == "3723250ms")
    }

    @Test func cliArgumentNeverTraps() {
        // Validation caps trims, but argument building must not crash on anything it's handed.
        #expect(TimeCode.cliArgument(1e20) == "360000s")
        #expect(TimeCode.cliArgument(-5) == "0s")
    }
}

@Suite("HexColor")
struct HexColorTests {

    @Test(arguments: ["#111111", "#C8FF0059", "#abcdef", " #FFFFFF "])
    func valid(_ text: String) { #expect(HexColor.isValid(text)) }

    @Test(arguments: ["111111", "#12345", "#1234567", "#GGGGGG", "", "#"])
    func invalid(_ text: String) { #expect(!HexColor.isValid(text)) }

    @Test func opaqueColorsOmitAlpha() {
        #expect(HexColor.string(red: 17 / 255, green: 17 / 255, blue: 17 / 255) == "#111111")
        #expect(HexColor.string(red: 1, green: 0, blue: 0, alpha: 1) == "#FF0000")
    }

    @Test func translucentColorsPutAlphaFirst() {
        #expect(HexColor.string(red: 0, green: 1, blue: 0, alpha: 0.5) == "#8000FF00")
    }

    @Test func roundTrips() throws {
        let rgba = try #require(HexColor.components("#80112233"))
        #expect(HexColor.string(red: rgba.red, green: rgba.green, blue: rgba.blue, alpha: rgba.alpha) == "#80112233")
    }
}

@Suite("OutputPathResolver")
struct OutputPathResolverTests {
    let target = URL(fileURLWithPath: "/tmp/out/clip.mp4")

    @Test func keepsFreePath() {
        #expect(OutputPathResolver.resolve(target, policy: .rename, fileExists: { _ in false }) == target)
    }

    @Test func overwriteKeepsExistingPath() {
        #expect(OutputPathResolver.resolve(target, policy: .overwrite, fileExists: { _ in true }) == target)
    }

    @Test func renameMatchesCLINaming() {
        let taken: Set<String> = ["/tmp/out/clip.mp4", "/tmp/out/clip (1).mp4"]
        let resolved = OutputPathResolver.resolve(target, policy: .rename) { taken.contains($0.path(percentEncoded: false)) }
        #expect(resolved.path(percentEncoded: false) == "/tmp/out/clip (2).mp4")
    }
}

@Suite("Form validation")
struct ValidationTests {

    // MARK: Clip

    @Test func validClipForm() throws {
        let form = ClipForm(input: "https://clips.twitch.tv/BashfulHelpfulSalamanderPrimeMe",
                            outputPath: "/Users/me/Movies/clip.mp4", quality: .named("720p"))
        let options = try #require(form.validate().value)
        #expect(options == .clip(ClipDownloadOptions(clipSlug: "BashfulHelpfulSalamanderPrimeMe",
                                                    outputURL: URL(fileURLWithPath: "/Users/me/Movies/clip.mp4"),
                                                    quality: .named("720p"))))
    }

    @Test(arguments: [
        ("", "Enter a clip URL or ID."),
        ("not a url!!", "That isn't a valid Twitch clip URL or ID."),
        ("https://www.twitch.tv/videos/436785577", "That's a VOD link. Use the VOD tab for VODs."),
    ])
    func badClipInput(_ input: String, _ message: String) {
        let issues = ClipForm(input: input, outputPath: "/tmp/a.mp4").validate().issues
        #expect(issues == [ValidationIssue(field: .input, message: message)])
    }

    @Test(arguments: [
        ("", "Choose an output file."),
        ("clip.mp4", "The output must be a full path."),
        ("/tmp/clip.mov", "The output file must end in .mp4."),
    ])
    func badClipOutput(_ path: String, _ message: String) {
        let issues = ClipForm(input: "SomeClipSlug", outputPath: path).validate().issues
        #expect(issues == [ValidationIssue(field: .output, message: message)])
    }

    @Test func tildeOutputIsExpanded() throws {
        let options = try #require(ClipForm(input: "SomeClipSlug", outputPath: "~/Movies/c.mp4").validate().value)
        #expect(options.outputURL.path(percentEncoded: false).hasPrefix(NSHomeDirectory()))
    }

    /// The CLI only ever sees the staging file, named after the destination folder.
    @Test func quotesAreFineInTheNameButNotInTheFolder() {
        #expect(ClipForm(input: "SomeClipSlug", outputPath: #"/tmp/Match "Final".mp4"#).validate().isValid)
        #expect(ClipForm(input: "SomeClipSlug", outputPath: #"/tmp/My "Clips"/a.mp4"#).validate().issues
                == [ValidationIssue(field: .output, message: #"The folder's path can't contain double quotes (")."#)])
    }

    // MARK: VOD + trim

    @Test func validVODWithTrim() throws {
        var form = VideoForm(input: "436785577", outputPath: "/tmp/v.mp4")
        form.trimEnabled = true
        form.trimStart = "1:00"
        form.trimEnd = "0:01:15"
        let options = try #require(form.validate(durationSeconds: 7470).value)
        guard case .video(let video) = options else { Issue.record("not a video"); return }
        #expect(video.trimStart == 60)
        #expect(video.trimEnd == 75)
    }

    @Test func trimIgnoredWhenDisabled() throws {
        let form = VideoForm(input: "436785577", outputPath: "/tmp/v.mp4", trimEnabled: false,
                             trimStart: "garbage", trimEnd: "")
        guard case .video(let video) = try #require(form.validate().value) else { return }
        #expect(video.trimStart == nil && video.trimEnd == nil)
    }

    @Test(arguments: [
        ("2:00", "1:00", "End time must be after the start time."),
        ("1:00", "1:00", "End time must be after the start time."),
        ("abc", "", "Start time isn't valid. Use h:mm:ss, m:ss or seconds."),
        ("", "1:99", "End time isn't valid. Use h:mm:ss, m:ss or seconds."),
        ("", "", "Enter a start time, an end time, or both."),
        ("3:00:00", "", "Start time is past the end of the video (2:04:30)."),
        ("", "2:05:00", "End time is past the end of the video (2:04:30)."),
        // An end on its own is measured from 0; the CLI ignores `--ending 0s` and downloads everything.
        ("", "0", "End time must be after the start time."),
        ("", "0:00", "End time must be after the start time."),
    ])
    func badTrim(_ start: String, _ end: String, _ message: String) {
        let form = VideoForm(input: "436785577", outputPath: "/tmp/v.mp4", trimEnabled: true,
                             trimStart: start, trimEnd: end)
        #expect(form.validate(durationSeconds: 7470).issues == [ValidationIssue(field: .trim, message: message)])
    }

    @Test(arguments: [
        ("99999999999999999999", ""), ("", "9999999999999999h"), ("999999999999999999:00", ""), ("100h1s", ""),
    ])
    func hugeTrimsAreRejectedEvenWithoutInfo(_ start: String, _ end: String) {
        // Without Get Info there's no duration to compare with; these used to crash at job start.
        let form = VideoForm(input: "436785577", outputPath: "/tmp/v.mp4", trimEnabled: true,
                             trimStart: start, trimEnd: end)
        #expect(form.validate().issues == [ValidationIssue(field: .trim, message: "Times can't be longer than 100 hours.")])
    }

    @Test func hundredHoursIsStillAllowed() {
        let form = VideoForm(input: "436785577", outputPath: "/tmp/v.mp4", trimEnabled: true,
                             trimStart: "", trimEnd: "100h")
        #expect(form.validate().isValid)
    }

    @Test func vodTabRejectsClipLinks() {
        let issues = VideoForm(input: "https://clips.twitch.tv/SomeClipSlug", outputPath: "/tmp/v.mp4").validate().issues
        #expect(issues.map(\.field) == [.input])
    }

    /// The CLI picks video or audio from the extension, so it must agree with the quality.
    @Test func vodExtensionMatchesQuality() {
        #expect(VideoForm(input: "1", outputPath: "/tmp/v.mp4").validate().isValid)
        #expect(VideoForm(input: "1", outputPath: "/tmp/v.m4a", quality: .audioOnly).validate().isValid)
        #expect(VideoForm(input: "1", outputPath: "/tmp/v.m4a").validate().issues
                == [ValidationIssue(field: .output, message: "The output file must end in .mp4.")])
        #expect(VideoForm(input: "1", outputPath: "/tmp/v.mp4", quality: .audioOnly).validate().issues
                == [ValidationIssue(field: .output, message: "The output file must end in .m4a.")])
        #expect(!VideoForm(input: "1", outputPath: "/tmp/v.mkv").validate().isValid)
    }

    // MARK: VOD + companion chat

    @Test func vodWithoutChatQueuesOnlyTheVideo() throws {
        let form = VideoForm(input: "436785577", outputPath: "/tmp/v.mp4")
        let jobs = try #require(form.validateJobs(chat: nil).value)
        #expect(jobs == [try #require(form.validate().value)])
    }

    @Test func vodWithChatQueuesChatFirstWithSameIDAndTrim() throws {
        let form = VideoForm(input: "https://www.twitch.tv/videos/436785577", outputPath: "/tmp/Xbox - Briefing.mp4",
                             quality: .named("720p30"), trimEnabled: true, trimStart: "1:00", trimEnd: "1:15")
        let jobs = try #require(form.validateJobs(durationSeconds: 7470,
                                                  chat: CompanionChat(format: .html, embedImages: true)).value)
        try #require(jobs.count == 2)
        guard case .chatDownload(let chat) = jobs[0], case .video(let video) = jobs[1] else {
            Issue.record("expected [chat, video], got \(jobs.map(\.kindName))"); return
        }
        #expect(video == VideoDownloadOptions(videoID: "436785577", outputURL: URL(fileURLWithPath: "/tmp/Xbox - Briefing.mp4"),
                                              quality: .named("720p30"), trimStart: 60, trimEnd: 75))
        #expect(chat == ChatDownloadOptions(id: "436785577", outputURL: URL(fileURLWithPath: "/tmp/Xbox - Briefing - Chat.html"),
                                            trimStart: 60, trimEnd: 75, embedImages: true))
    }

    /// A17: Keep Both renames a taken name when the file moves into place, and the chat finishes
    /// first, so "Episode - Chat.json" used to sit next to an *older* "Episode.mp4" while the new
    /// video became "Episode (1).mp4". The pair is named together now.
    @Test(arguments: [
        (["/tmp/Episode.mp4"], "/tmp/Episode (1).mp4", "/tmp/Episode (1) - Chat.json"),
        (["/tmp/Episode - Chat.json"], "/tmp/Episode (1).mp4", "/tmp/Episode (1) - Chat.json"),
        (["/tmp/Episode.mp4", "/tmp/Episode (1) - Chat.json"], "/tmp/Episode (2).mp4", "/tmp/Episode (2) - Chat.json"),
        ([], "/tmp/Episode.mp4", "/tmp/Episode - Chat.json"),
    ])
    func keepBothNamesTheVideoAndItsChatTogether(_ existing: [String], _ videoPath: String, _ chatPath: String) throws {
        let form = VideoForm(input: "1", outputPath: "/tmp/Episode.mp4")
        let jobs = try #require(form.validateJobs(chat: CompanionChat(), collision: .rename,
                                                  fileExists: { existing.contains($0.path(percentEncoded: false)) }).value)
        #expect(jobs.map { $0.outputURL.path(percentEncoded: false) } == [chatPath, videoPath])
    }

    @Test func replaceKeepsThePairsNames() throws {
        let form = VideoForm(input: "1", outputPath: "/tmp/Episode.mp4")
        let jobs = try #require(form.validateJobs(chat: CompanionChat(), collision: .overwrite,
                                                  fileExists: { _ in true }).value)
        #expect(jobs.map { $0.outputURL.lastPathComponent } == ["Episode - Chat.json", "Episode.mp4"])
    }

    @Test func companionTextChatNeverEmbedsImages() throws {
        let form = VideoForm(input: "1", outputPath: "/tmp/v.mp4")
        let jobs = try #require(form.validateJobs(chat: CompanionChat(format: .txt, embedImages: true)).value)
        guard case .chatDownload(let chat) = jobs.first else { Issue.record("chat should be first"); return }
        #expect(chat.embedImages == false)
        #expect(chat.outputURL.lastPathComponent == "v - Chat.txt")
    }

    @Test func invalidVODQueuesNothingEvenWithChat() {
        let form = VideoForm(input: "https://clips.twitch.tv/SomeClipSlug", outputPath: "/tmp/v.mp4")
        let result = form.validateJobs(chat: CompanionChat())
        #expect(result.value == nil)
        #expect(result.issues == form.validate().issues)
    }

    // MARK: VOD compression

    @Test func compressionGoesOnTheVideoNotTheChat() throws {
        let form = VideoForm(input: "1", outputPath: "/tmp/v.mp4")
        let jobs = try #require(form.validateJobs(chat: CompanionChat(), compression: .small).value)
        guard jobs.count == 2, case .chatDownload = jobs[0], case .video(let video) = jobs[1] else {
            Issue.record("expected [chat, video], got \(jobs.map(\.kindName))"); return
        }
        #expect(video.compression == .small)
    }

    @Test func audioOnlyIsNeverCompressed() throws {
        let form = VideoForm(input: "1", outputPath: "/tmp/v.m4a", quality: .audioOnly)
        guard case .video(let video) = try #require(form.validate(compression: .balanced).value) else {
            Issue.record("expected a VOD job"); return
        }
        #expect(video.compression == nil)
    }

    // MARK: Chat download

    @Test func chatAcceptsVODsAndClips() {
        #expect(ChatDownloadForm(input: "436785577", outputPath: "/tmp/c.json").validate().isValid)
        #expect(ChatDownloadForm(input: "https://clips.twitch.tv/SomeClipSlug", outputPath: "/tmp/c.json").validate().isValid)
    }

    @Test func chatExtensionMustMatchFormat() {
        let issues = ChatDownloadForm(input: "1", outputPath: "/tmp/c.json", format: .html).validate().issues
        #expect(issues == [ValidationIssue(field: .output, message: "The output file must end in .html.")])
    }

    @Test func embedImagesDroppedForText() throws {
        let form = ChatDownloadForm(input: "1", outputPath: "/tmp/c.txt", format: .txt, embedImages: true)
        guard case .chatDownload(let chat) = try #require(form.validate().value) else { return }
        #expect(chat.embedImages == false)
    }

    // MARK: Chat render

    @Test func validRender() {
        #expect(ChatRenderForm(inputPath: "/tmp/c.json", outputPath: "/tmp/c.mp4").validate().isValid)
        #expect(ChatRenderForm(inputPath: "/tmp/c.json.gz", outputPath: "/tmp/c.mp4").validate().isValid)
    }

    @Test(arguments: [
        (ChatRenderForm(inputPath: "/tmp/c.json", outputPath: "/tmp/c.mp4", width: 351), "Width and height must be even numbers (required by the H.264 encoder)."),
        (ChatRenderForm(inputPath: "/tmp/c.json", outputPath: "/tmp/c.mp4", height: 0), "Width and height must be greater than zero."),
        (ChatRenderForm(inputPath: "/tmp/c.json", outputPath: "/tmp/c.mp4", framerate: 0), "Framerate must be between 1 and 240."),
        (ChatRenderForm(inputPath: "/tmp/c.json", outputPath: "/tmp/c.mp4", fontSize: 500), "Font size must be between 1 and 200."),
        (ChatRenderForm(inputPath: "/tmp/c.json", outputPath: "/tmp/c.mp4", backgroundColor: "red"), "Background color must be #RRGGBB or #AARRGGBB."),
    ])
    func badRenderSettings(_ form: ChatRenderForm, _ message: String) {
        #expect(form.validate().issues == [ValidationIssue(field: .render, message: message)])
    }

    @Test func renderInputMustBeJSON() {
        let issues = ChatRenderForm(inputPath: "/tmp/c.txt", outputPath: "/tmp/c.mp4").validate().issues
        #expect(issues == [ValidationIssue(field: .input, message: "The chat file must be .json or .json.gz.")])
    }

    // MARK: Missing binaries

    @Test func missingBinariesBlockJobs() {
        let cliMissing = LocateResult.missing(.cli, searched: [URL(fileURLWithPath: "/nowhere/TwitchDownloaderCLI")])
        let ffmpegMissing = LocateResult.missing(.ffmpeg, searched: [URL(fileURLWithPath: "/nowhere/ffmpeg")])
        let found = LocateResult.found(URL(fileURLWithPath: "/bin/x"))

        #expect(Validation.binaryIssues(cli: cliMissing, ffmpeg: found, needsFFmpeg: true).count == 1)
        #expect(Validation.binaryIssues(cli: found, ffmpeg: ffmpegMissing, needsFFmpeg: true).count == 1)
        #expect(Validation.binaryIssues(cli: found, ffmpeg: ffmpegMissing, needsFFmpeg: false).isEmpty)
        #expect(Validation.binaryIssues(cli: found, ffmpeg: found, needsFFmpeg: true).isEmpty)

        let message = Validation.binaryIssues(cli: cliMissing, ffmpeg: found, needsFFmpeg: true)[0].message
        #expect(message.contains("TwitchDownloaderCLI not found"))
        #expect(message.contains("/nowhere/TwitchDownloaderCLI"))
    }
}

@Suite("FileNamer")
struct FileNamerTests {

    @Test(arguments: [
        ("Breathtaking ", "Breathtaking"),
        ("E3 2019: Xbox / Briefing", "E3 2019- Xbox - Briefing"),
        ("..hidden", "hidden"),
        ("tab\tand\nnewline", "tab and newline"),
        ("", "Untitled"),
        ("   ", "Untitled"),
    ])
    func sanitises(_ raw: String, _ expected: String) {
        #expect(FileNamer.safeFileName(raw) == expected)
    }

    @Test func truncatesLongNames() {
        #expect(FileNamer.safeFileName(String(repeating: "a", count: 300)).count == 200)
    }

    /// macOS limits a name to 255 UTF-16 units, not characters; leave room for
    /// " - Chat", " (12)", " (incomplete)" and the extension.
    @Test(arguments: [
        String(repeating: "😀", count: 150),                      // 2 units each
        String(repeating: "👨‍👩‍👧‍👦", count: 40),                 // 11 units each
        String(repeating: "e\u{301}\u{302}\u{303}", count: 120), // 4 units each
    ])
    func capsByUTF16UnitsWithoutSplittingCharacters(_ raw: String) {
        let name = FileNamer.safeFileName(raw)
        #expect(name.utf16.count <= 200)
        #expect(name.utf16.count > 180)
        #expect(raw.hasPrefix(name), "cuts only between whole characters")
    }

    @Test(arguments: [
        ("/Users/me/Movies/a.mp4", "m4a", "/Users/me/Movies/a.m4a"),
        ("/Users/me/Movies/Ver. 2.0 (1).m4a", "mp4", "/Users/me/Movies/Ver. 2.0 (1).mp4"),
        ("~/Movies/a.json", "html", "~/Movies/a.html"),
        ("/tmp/noext", "mp4", "/tmp/noext.mp4"),
    ])
    func swapsExtensions(_ path: String, _ ext: String, _ expected: String) {
        #expect(FileNamer.replacingExtension(of: path, with: ext) == expected)
    }

    @Test func stagingNameIsTheJobsOwnWithTheSameExtensionAndNoQuotes() throws {
        let id = try #require(UUID(uuidString: "1A2B3C4D-0000-0000-0000-000000000000"))
        let staging = FileNamer.stagingURL(for: URL(fileURLWithPath: #"/Users/me/Movies/XBOX - Match "Final".mp4"#), jobID: id)
        #expect(staging.path(percentEncoded: false) == "/Users/me/Movies/XBOX - Match 'Final'.partial-1a2b3c4d.mp4")
        #expect(staging.pathExtension == "mp4", "the CLI picks the format from the extension")
    }

    @Test func stagingNameFitsEvenForAMaximalName() {
        let name = String(repeating: "a", count: 251) + ".m4a" // 255 UTF-16 units, the limit
        let staging = FileNamer.stagingURL(for: URL(fileURLWithPath: "/tmp/" + name), jobID: UUID())
        #expect(staging.lastPathComponent.utf16.count <= 255)
        #expect(staging.pathExtension == "m4a")
    }

    @Test func incompleteNameKeepsTheExtension() {
        #expect(FileNamer.incompleteURL(for: URL(fileURLWithPath: "/tmp/E3 (1).mp4")).path(percentEncoded: false)
                == "/tmp/E3 (1) (incomplete).mp4")
    }

    @Test func baseNameUsesChannelAndTitle() {
        let info = MediaInfo(title: "Breathtaking ", channel: "XBOX", durationSeconds: 23, qualities: [])
        #expect(FileNamer.baseName(id: "Slug", info: info) == "XBOX - Breathtaking")
        #expect(FileNamer.baseName(id: "Slug", info: nil) == "Slug")
        #expect(FileNamer.baseName(id: "Slug", info: MediaInfo(title: "", channel: nil, qualities: [])) == "Slug")
    }

    @Test func pathJoinsFolderNameAndExtension() {
        #expect(FileNamer.path(folder: URL(fileURLWithPath: "/Users/me/Movies", isDirectory: true),
                               baseName: "XBOX - Breathtaking", ext: "mp4") == "/Users/me/Movies/XBOX - Breathtaking.mp4")
    }

    @Test(arguments: [
        ("/Users/me/Movies/Xbox - Briefing.mp4", ChatFormat.json, "/Users/me/Movies/Xbox - Briefing - Chat.json"),
        ("/Users/me/Movies/Xbox - Briefing.m4a", .html, "/Users/me/Movies/Xbox - Briefing - Chat.html"),
        ("/tmp/E3 2019 (1).mp4", .txt, "/tmp/E3 2019 (1) - Chat.txt"),
    ])
    func companionChatSitsNextToTheVideo(_ video: String, _ format: ChatFormat, _ expected: String) {
        #expect(FileNamer.companionChatURL(for: URL(fileURLWithPath: video), format: format)
            .path(percentEncoded: false) == expected)
    }
}

@Suite("AppSettings")
struct AppSettingsTests {

    func fresh() -> UserDefaults {
        let name = "AppSettingsTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @Test func defaults() {
        let settings = AppSettings(defaults: fresh())
        #expect(settings.cliPath.isEmpty)
        #expect(settings.collisionPolicy == .rename)
        #expect(settings.defaultQuality == .best)
        #expect(settings.outputFolder.lastPathComponent == "Downloads")
        #expect(settings.downloadThreads == 4, "the CLI's own default")
    }

    @Test(arguments: [(8, 8), (1, 1), (16, 16), (0, 4), (-3, 1), (99, 16)])
    func downloadThreadsStayInRange(_ stored: Int, _ expected: Int) {
        let defaults = fresh()
        defaults.set(stored, forKey: SettingsKey.downloadThreads)
        #expect(AppSettings(defaults: defaults).downloadThreads == expected)
    }

    @Test func storedValues() {
        let defaults = fresh()
        defaults.set("Overwrite", forKey: SettingsKey.collisionPolicy)
        defaults.set("1080p60", forKey: SettingsKey.defaultQuality)
        defaults.set("~/Movies", forKey: SettingsKey.outputFolder)
        let settings = AppSettings(defaults: defaults)
        #expect(settings.collisionPolicy == .overwrite)
        #expect(settings.defaultQuality == .named("1080p60"))
        #expect(settings.outputFolder.path(percentEncoded: false).hasPrefix(NSHomeDirectory()))
    }

    /// Clearing the Default folder field stores "", which must not mean "the working directory".
    @Test(arguments: ["", "   "])
    func emptyFolderMeansDownloads(_ stored: String) {
        let defaults = fresh()
        defaults.set(stored, forKey: SettingsKey.outputFolder)
        #expect(AppSettings(defaults: defaults).outputFolder.lastPathComponent == "Downloads")
        #expect(AppSettings.outputFolderURL(stored: stored).lastPathComponent == "Downloads")
        #expect(AppSettings.outputFolderURL(stored: "~/Movies").path(percentEncoded: false)
                == NSHomeDirectory() + "/Movies/")
    }

    @Test(arguments: [("Best", QualityChoice.best), ("Worst", .worst), ("Audio only", .audioOnly), ("720p30", .named("720p30"))])
    func qualityRoundTrip(_ stored: String, _ choice: QualityChoice) {
        #expect(QualityChoice(storedValue: stored) == choice)
        #expect(QualityChoice(storedValue: choice.label) == choice)
    }
}

@Suite("Validation.visible")
struct VisibleIssuesTests {
    let all: [ValidationIssue] = [
        .init(field: .input, message: "i"), .init(field: .output, message: "o"),
        .init(field: .trim, message: "t"), .init(field: .render, message: "r"),
    ]

    @Test func untouchedFieldsStayQuiet() {
        #expect(Validation.visible(all, hasInput: false, hasOutput: false).map(\.message) == ["t", "r"])
        #expect(Validation.visible(all, hasInput: true, hasOutput: false).map(\.message) == ["i", "t", "r"])
        #expect(Validation.visible(all, hasInput: true, hasOutput: true).count == 4)
    }
}

@Suite("Quality after Get Info")
struct QualityReconcileTests {
    let vod = ["1080p60", "480p30"].map { QualityOption(name: $0, label: $0) }
        + [QualityOption(name: "audio", label: "Audio only", isAudioOnly: true)]

    func reconcile(_ current: QualityChoice, _ options: [QualityOption], default d: QualityChoice = .best,
                   isClip: Bool = false) -> QualityChoice {
        QualityChoice.reconciled(current, options: options, default: d, isClip: isClip)
    }

    /// A14: a quality picked for the previous VOD must not survive onto one that lacks it.
    @Test func staleNamedQualityFallsBackToTheDefaultThenBest() {
        #expect(reconcile(.named("720p30"), vod) == .best)
        #expect(reconcile(.named("720p30"), vod, default: .named("480p30")) == .named("480p30"))
        #expect(reconcile(.named("720p30"), vod, default: .worst) == .worst)
        #expect(reconcile(.named("720p30"), vod, default: .named("2160p60")) == .best)
    }

    @Test func offeredNamedQualityIsKept() {
        #expect(reconcile(.named("480p30"), vod, default: .named("1080p60")) == .named("480p30"))
    }

    @Test func sameHeightMatchesAcrossFrameRates() {
        let thirty = ["1080p30", "720p30"].map { QualityOption(name: $0, label: $0) }
        #expect(reconcile(.named("720p60"), thirty) == .named("720p30"))
    }

    @Test func explicitKeywordChoicesAreKept() {
        #expect(reconcile(.worst, vod, default: .named("1080p60")) == .worst)
        #expect(reconcile(.audioOnly, vod, default: .named("1080p60")) == .audioOnly)
        #expect(reconcile(.best, vod, default: .named("480p30")) == .best)
    }

    /// A15: clip names carry the frame rate when Twitch reports one.
    @Test func clipDefaultMatchesByHeight() {
        let clip = ["1080p60", "720p30"].map { QualityOption(name: $0, label: $0) }
        #expect(reconcile(.best, clip, default: .named("720p60"), isClip: true) == .named("720p30"))
        let zeroFPS = ["1080p", "720p"].map { QualityOption(name: $0, label: $0) }
        #expect(reconcile(.best, zeroFPS, default: .named("1080p60"), isClip: true) == .named("1080p"))
        #expect(reconcile(.best, zeroFPS, default: .named("160p30"), isClip: true) == .best)
        #expect(reconcile(.best, zeroFPS, default: .audioOnly, isClip: true) == .best)
    }

    /// Best is the first video quality Get Info lists (the source) and Worst the last, as the
    /// CLI picks them; audio is listed last but never counts.
    @Test func streamNameIsWhatTheCLIDownloads() {
        #expect(QualityChoice.best.streamName(in: vod) == "1080p60")
        #expect(QualityChoice.worst.streamName(in: vod) == "480p30")
        #expect(QualityChoice.named("480p30").streamName(in: vod) == "480p30")
        #expect(QualityChoice.audioOnly.streamName(in: vod) == nil)
        // A channel without transcodes: Best and Worst are both the source.
        let sourceOnly = [vod[0], vod[2]]
        #expect(QualityChoice.worst.streamName(in: sourceOnly) == "1080p60")
    }

    /// Before Get Info nothing is certain: a default of "1080p60" downloads 1080p30 from a
    /// 30 fps VOD (the CLI matches the height).
    @Test func nothingIsKnownBeforeGetInfo() {
        #expect(QualityChoice.best.streamName(in: []) == nil)
        #expect(QualityChoice.worst.streamName(in: []) == nil)
        #expect(QualityChoice.named("1080p60").streamName(in: []) == nil)
        #expect(QualityChoice.named("720p60").streamName(in: vod) == nil, "not listed")
    }

    @Test func frameRateComesFromTheName() {
        #expect(QualityChoice.frameRate(of: "1080p60") == 60)
        #expect(QualityChoice.frameRate(of: "720p30") == 30)
        #expect(QualityChoice.frameRate(of: "1080p") == nil, "clip names without a rate")
        #expect(QualityChoice.frameRate(of: "audio") == nil)
        #expect(QualityChoice.frameRate(of: "1080p60 (Source)") == nil, "labels aren't names")
    }
}
