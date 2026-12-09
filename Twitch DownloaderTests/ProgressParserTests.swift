import Foundation
import Testing
@testable import Twitch_Downloader

@Suite("LineSplitter")
struct LineSplitterTests {

    @Test func splitsOnCarriageReturnAndNewline() {
        var s = LineSplitter()
        #expect(s.append(Data("a 1%\ra 2%\rdone\n".utf8)) == ["a 1%", "a 2%", "done"])
    }

    @Test func crlfIsOneBreak() {
        var s = LineSplitter()
        #expect(s.append(Data("one\r\ntwo\r\n".utf8)) == ["one", "two"])
    }

    @Test func newlineThenCarriageReturnYieldsEmptyLine() {
        // The CLI writes "\n\r" when switching from one progress template to the next.
        var s = LineSplitter()
        #expect(s.append(Data("100%\n\r[STATUS] - next\n".utf8)) == ["100%", "", "[STATUS] - next"])
    }

    @Test func keepsPartialLinesAcrossChunks() {
        var s = LineSplitter()
        #expect(s.append(Data("[STATUS] - Down".utf8)).isEmpty)
        #expect(s.append(Data("loading 5%\r".utf8)) == ["[STATUS] - Downloading 5%"])
        #expect(s.append(Data("tail".utf8)).isEmpty)
        #expect(s.finish() == ["tail"])
        #expect(s.finish().isEmpty)
    }

    @Test func crlfSplitAcrossChunks() {
        var s = LineSplitter()
        #expect(s.append(Data("a\r".utf8)) == ["a"])
        #expect(s.append(Data("\nb\n".utf8)) == ["b"])
    }

    @Test func multibyteUTF8Survives() {
        var s = LineSplitter()
        let bytes = Array("Ünïcødé ✓\n".utf8)
        // Feed one byte at a time to split multi-byte characters across chunks.
        var lines: [String] = []
        for byte in bytes { lines += s.append(Data([byte])) }
        #expect(lines == ["Ünïcødé ✓"])
    }
}

@Suite("ProgressParser")
struct ProgressParserTests {

    // MARK: Single lines, taken verbatim from the captured fixtures

    static let samples: [(line: String, expected: CLILine)] = [
        ("[STATUS] - Downloading 45% [2/4]",
         .progress(ProgressInfo(label: "Downloading", percent: 45, step: 2, totalSteps: 4,
                                message: "Downloading 45% [2/4]"))),
        ("[STATUS] - Finalizing Video 0% [4/4] ",
         .progress(ProgressInfo(label: "Finalizing Video", percent: 0, step: 4, totalSteps: 4,
                                message: "Finalizing Video 0% [4/4]"))),
        ("[STATUS] - Downloading Clip 100%",
         .progress(ProgressInfo(label: "Downloading Clip", percent: 100, message: "Downloading Clip 100%"))),
        ("[STATUS] - Embedding Images 0%          ",
         .progress(ProgressInfo(label: "Embedding Images", percent: 0, message: "Embedding Images 0%"))),
        ("[STATUS] - Rendering Video 42% (0h0m12s Elapsed | 0h0m9s Remaining)",
         .progress(ProgressInfo(label: "Rendering Video", percent: 42,
                                message: "Rendering Video 42% (0h0m12s Elapsed | 0h0m9s Remaining)"))),
        ("[STATUS] - Fetching Video Info [1/4]", .status("Fetching Video Info [1/4]")),
        ("[STATUS] - Fetching Clip Info", .status("Fetching Clip Info")),
        ("[STATUS] - Writing Output File", .status("Writing Output File")),
        ("[INFO] - FINISHED. RENDER TIME: 0.8s SPEED: 78.99x", .info("FINISHED. RENDER TIME: 0.8s SPEED: 78.99x")),
        ("[INFO] - '/tmp/a/clip.mp4' will be renamed to '/tmp/a/clip (1).mp4'", .renamed(to: "/tmp/a/clip (1).mp4")),
        ("[WARNING] - Something odd", .warning("Something odd")),
        ("[ERROR] - Unable to parse Clip ID/URL.", .error("Unable to parse Clip ID/URL.")),
        ("[VERBOSE] - detail", .verbose("detail")),
        ("<FFMPEG> frame=  100 fps=50", .ffmpeg("frame=  100 fps=50")),
        ("Unhandled exception. System.NullReferenceException: Object reference not set to an instance of an object.",
         .crash("Unhandled exception. System.NullReferenceException: Object reference not set to an instance of an object.")),
        ("   at TwitchDownloaderCore.TwitchHelper.GetShareClipRenderStatus(String clipId)",
         .other("at TwitchDownloaderCore.TwitchHelper.GetShareClipRenderStatus(String clipId)")),
    ]

    @Test(arguments: samples)
    func parsesLine(_ sample: (line: String, expected: CLILine)) {
        #expect(ProgressParser.parse(sample.line) == sample.expected)
    }

    // MARK: Every line of every captured fixture

    static let stdoutFixtures = [
        "clipdownload", "clipdownload-rename", "clipdownload-exists", "clipdownload-badid",
        "clipdownload-dead", "clipdownload-noffmpeg", "videodownload", "videodownload-audio",
        "chatdownload", "chatdownload-txt", "chatdownload-html", "chatrender",
    ]

    @Test(arguments: stdoutFixtures)
    func everyFixtureLineIsRecognised(_ name: String) throws {
        let lines = try Fixture.lines("\(name).stdout.txt").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        #expect(!lines.isEmpty)
        for line in lines {
            if case .other = ProgressParser.parse(line) {
                Issue.record("Unclassified line in \(name): \(line)")
            }
        }
    }

    /// Expected phase sequence (labels of progress lines, de-duplicated) per fixture.
    static let phases: [(name: String, phases: [String])] = [
        ("clipdownload", ["Downloading Clip", "Encoding Clip Metadata"]),
        ("videodownload", ["Downloading", "Verifying Parts", "Finalizing Video"]),
        ("videodownload-audio", ["Downloading", "Verifying Parts", "Finalizing Video"]),
        ("chatdownload", ["Downloading", "Downloading Embed Images", "Embedding Images", "Backfilling Commenter Info"]),
        ("chatdownload-txt", ["Downloading"]),
        ("chatrender", ["Rendering Video"]),
    ]

    @Test(arguments: phases)
    func replayReachesHundredPercentInOrder(_ fixture: (name: String, phases: [String])) throws {
        var seen: [String] = []
        var lastPercentPerPhase: [String: Int] = [:]
        for line in try Fixture.lines("\(fixture.name).stdout.txt") {
            guard case .progress(let info) = ProgressParser.parse(line) else { continue }
            if seen.last != info.label { seen.append(info.label) }
            lastPercentPerPhase[info.label] = info.percent
        }
        #expect(seen == fixture.phases)
        for phase in fixture.phases {
            #expect(lastPercentPerPhase[phase] == 100, "\(phase) should end at 100%")
        }
    }

    @Test func videodownloadReportsFourSteps() throws {
        let steps = try Fixture.lines("videodownload.stdout.txt").compactMap { line -> Int? in
            if case .progress(let info) = ProgressParser.parse(line) { return info.step }
            return nil
        }
        #expect(Set(steps) == [2, 3, 4])
    }

    @Test func crashFixtureStartsWithUnhandledException() throws {
        let first = try #require(Fixture.lines("clipdownload-dead.stderr.txt").first)
        guard case .crash(let text) = ProgressParser.parse(first) else {
            Issue.record("Expected crash, got \(ProgressParser.parse(first))")
            return
        }
        #expect(text.contains("System.AggregateException"))
    }
}

@Suite("ProgressPercent")
struct ProgressPercentTests {

    /// The CLI's whole percentages survive the trip through a fraction, though 0.29 * 100 is
    /// 28.999… in binary.
    @Test func everyWholePercentRoundTrips() {
        for percent in 0...100 {
            let info = ProgressInfo(label: "Downloading", percent: percent, message: "Downloading \(percent)%")
            #expect(ProgressPercent.whole(info.fraction) == percent)
        }
    }

    static let continuous: [(fraction: Double, percent: Int)] = [
        (0.2936856, 29),  // the activity strip used to show "29.36856%"
        (0.4036948, 40),
        (0.0049, 0),
        (0.999999, 99),   // not finished, so not 100%
        (1, 100),
        (-0.5, 0),
        (1.002, 100),     // ffmpeg's last frame can pass the input's duration
        (.infinity, 100),
        (.nan, 0),
    ]

    @Test(arguments: continuous)
    func roundsContinuousProgressDown(_ sample: (fraction: Double, percent: Int)) {
        #expect(ProgressPercent.whole(sample.fraction) == sample.percent)
    }
}
