import Foundation
import Testing
@testable import Twitch_Downloader

@Suite("Compression")
struct CompressionTests {

    // MARK: Presets and arguments

    @Test func presetsUseTheCalibratedQualities() {
        #expect(CompressionQuality.allCases.map(\.videoToolboxQuality) == [60, 55, 50])
        #expect(CompressionQuality.allCases.map(\.label) == ["High", "Balanced", "Small"])
    }

    /// Before Get Info lists the stream, the caption gives both frame rates and never warns.
    @Test func captionBeforeGetInfoGivesBothFrameRates() {
        #expect(CompressionQuality.balanced.caption(for: nil) == "Balanced is usually 43–73% smaller than Twitch's "
            + "1080p30 file. At 1080p60, calm scenes come out about 50% smaller, but busy gameplay comes out bigger, "
            + "so the download is kept. It takes about 10\u{00A0}min per hour of 1080p30 video and 20\u{00A0}min for "
            + "1080p60 (on an M1\u{00A0}Pro).")
        #expect(CompressionQuality.small.caption(for: nil).contains("busy gameplay only about 20%, with softer detail"))
        for quality in CompressionQuality.allCases {
            #expect(quality.caption(for: nil).contains(quality.typicalSavings))
            #expect(quality.caption(for: "1080p") == quality.caption(for: nil), "a name without a frame rate")
            #expect(!quality.warns(for: nil))
        }
    }

    @Test func thirtyFPSCaptionHasOnlyThirtyFPSFigures() {
        #expect(CompressionQuality.balanced.caption(for: "720p30") == "Balanced is usually 43–73% smaller than "
            + "Twitch's 1080p30 file. It takes about 10\u{00A0}min per hour of video (1080p30 on an M1\u{00A0}Pro).")
        for quality in CompressionQuality.allCases {
            #expect(!quality.warns(for: "1080p30"))
            #expect(!quality.caption(for: "1080p30").contains("60"))
        }
    }

    /// Busy 60 fps gameplay comes out bigger at High and Balanced (measured at 1080p60 and
    /// 720p60), so the queue keeps the download after the whole encode.
    @Test func sixtyFPSWarnsAtHighAndBalanced() {
        #expect(CompressionQuality.high.warns(for: "1080p60"))
        #expect(CompressionQuality.balanced.warns(for: "720p60"))
        #expect(CompressionQuality.balanced.warns(for: "1080p50"), "anything above 30")
        #expect(!CompressionQuality.small.warns(for: "1080p60"), "Small still saves space")
        #expect(!CompressionQuality.balanced.warns(for: "1080p"), "no frame rate, no warning")
        #expect(CompressionQuality.balanced.caption(for: "1080p60") == "This quality is 60\u{00A0}fps. Busy gameplay "
            + "usually comes out bigger at Balanced, so the download is kept as it is, after about 20\u{00A0}min of "
            + "encoding per hour of video (1080p60 on an M1\u{00A0}Pro). Calm scenes come out about 50% smaller. "
            + "For mostly gameplay, choose Small or turn off Compress.")
        #expect(CompressionQuality.small.caption(for: "1080p60") == "This quality is 60\u{00A0}fps. Small makes busy "
            + "gameplay about 20% smaller, with visibly softer detail, and calm scenes about 65% smaller. It takes "
            + "about 20\u{00A0}min of encoding per hour of video (1080p60 on an M1\u{00A0}Pro).")
    }

    /// 720p60 gets less than half 1080p60's bitrate, so it saves less (measured 2026-12-09), and
    /// a lower 60 fps quality is closest to it.
    @Test func sixtyFPSFiguresFollowTheResolution() {
        #expect(CompressionQuality.small.caption(for: "720p60") == "This quality is 60\u{00A0}fps. Small makes busy "
            + "gameplay about 15% smaller, with visibly softer detail, and calm scenes about 55% smaller. It takes "
            + "about 12\u{00A0}min of encoding per hour of video (720p60 on an M1\u{00A0}Pro).")
        #expect(CompressionQuality.balanced.caption(for: "720p60").contains("Calm scenes come out about 40% smaller"))
        #expect(CompressionQuality.high.caption(for: "480p60").contains("about 30% smaller"))
        #expect(CompressionQuality.high.caption(for: "1440p60").contains("(1080p60 on an M1\u{00A0}Pro)"))
    }

    @Test(arguments: CompressionQuality.allCases)
    func compressArguments(_ quality: CompressionQuality) {
        let input = URL(fileURLWithPath: #"/Users/me/My Movies/XBOX - Match 'Final'.partial-1a2b3c4d.mp4"#)
        let output = URL(fileURLWithPath: #"/Users/me/My Movies/XBOX - Match 'Final'.compressing-1a2b3c4d.mp4"#)
        #expect(FFmpegArgumentBuilder.compress(input: input, output: output, quality: quality) == [
            "-hide_banner", "-nostdin", "-nostats", "-loglevel", "info", "-progress", "pipe:1", "-y",
            "-hwaccel", "videotoolbox",
            "-i", "/Users/me/My Movies/XBOX - Match 'Final'.partial-1a2b3c4d.mp4",
            "-map", "0:v:0", "-map", "0:a?", "-map_metadata", "0",
            "-c:v", "hevc_videotoolbox", "-q:v", String(quality.videoToolboxQuality), "-tag:v", "hvc1",
            "-c:a", "copy",
            "/Users/me/My Movies/XBOX - Match 'Final'.compressing-1a2b3c4d.mp4",
        ])
    }

    @Test func encodeFileSitsNextToTheDownloadWithItsOwnTag() {
        let id = UUID(uuidString: "1A2B3C4D-0000-4000-8000-000000000001")!
        let destination = URL(fileURLWithPath: #"/Users/me/Movies/XBOX - Match "Final".mp4"#)
        #expect(FileNamer.stagingURL(for: destination, jobID: id, tag: "compressing").path(percentEncoded: false)
            == "/Users/me/Movies/XBOX - Match 'Final'.compressing-1a2b3c4d.mp4")
        #expect(FileNamer.stagingURL(for: destination, jobID: id).lastPathComponent
            == "XBOX - Match 'Final'.partial-1a2b3c4d.mp4", "the default tag is unchanged")
    }

    // MARK: Savings

    let english = Locale(identifier: "en_US")

    @Test func summaryNamesBothSizesAndThePercentage() {
        let result = CompressionResult(originalBytes: 6_200_000_000, compressedBytes: 2_400_000_000)
        #expect(result.summary(locale: english) == "Compressed to 2.4 GB from 6.2 GB (61% smaller)")
        #expect(result.shortSummary == "61% smaller")
    }

    @Test func percentRoundsDownAndNeverClaimsTooMuch() {
        func text(_ original: Int64, _ compressed: Int64) -> String {
            CompressionResult(originalBytes: original, compressedBytes: compressed).savedPercentText
        }
        #expect(text(1_000, 1) == "99%", "never 100%")
        #expect(text(1_000, 999) == "<1%", "a real saving is never 0%")
        #expect(text(1_000, 1_000) == "0%")
        #expect(text(0, 0) == "0%")
        #expect(text(1_000, 383) == "61%", "61.7% rounds down")
    }

    /// Exact savings used to read one point low (floating point put 1 − 0.9 at 0.0999…).
    @Test func exactPercentagesAreExact() {
        func text(_ original: Int64, _ compressed: Int64) -> String {
            CompressionResult(originalBytes: original, compressedBytes: compressed).savedPercentText
        }
        #expect(text(1_000, 900) == "10%")
        #expect(text(1_000, 930) == "7%")
        #expect(text(1_000, 999) == "<1%")
        #expect(text(1_000, 1_000) == "0%")
        #expect(text(1_000, 1_270) == "0%", "a bigger file saved nothing")
        #expect(text(6_200_000_000, 3_100_000_000) == "50%")
        #expect(text(.max, .max / 2) == "50%", "no overflow at the largest sizes")
        #expect(text(.max, 1) == "99%")
        #expect(text(.max, .max - 1) == "<1%")
        #expect(CompressionResult(originalBytes: 1_000, compressedBytes: 900).shortSummary == "10% smaller")
    }

    @Test func resultIsStoredAsTwoByteCounts() throws {
        let result = CompressionResult(originalBytes: 6_200_000_000, compressedBytes: 2_400_000_000)
        let json = try #require(String(data: try JSONEncoder().encode(result), encoding: .utf8))
        #expect(json.contains(#""originalBytes":6200000000"#))
        #expect(json.contains(#""compressedBytes":2400000000"#))
        #expect(try JSONDecoder().decode(CompressionResult.self, from: Data(json.utf8)) == result)
    }

    // MARK: Progress

    @Test func durationFromTheInputDump() {
        #expect(FFmpegProgressParser.duration(in: "  Duration: 02:04:30.03, start: 0.000000, bitrate: 6093 kb/s")
            == 7470.03)
        #expect(FFmpegProgressParser.duration(in: "  Duration: N/A, start: 0.000000, bitrate: N/A") == nil)
        #expect(FFmpegProgressParser.duration(in: "  Stream #0:0[0x1](und): Video: h264") == nil)
        #expect(FFmpegProgressParser.duration(in: "Duration: 00:00:15.07, start: 0.000000") == 15.07,
                "the log trims lines before parsing")
    }

    /// The input dump repeats the file name and the VOD's own title and description. Text there
    /// that looks like a duration must not set the length: a one-minute "duration" on a
    /// two-hour VOD reached 100% after a minute.
    @Test func onlyFFmpegsOwnDurationLineCounts() {
        let lookalikes = [
            "Input #0, mov,mp4,m4a,3gp,3g2,mj2, from '/Users/me/Movies/Duration: 00:01:00.partial-1a2b3c4d.mp4':",
            "  Metadata:",
            "    title           : Duration: 00:01:00 any% speedrun",
            "    comment         : Duration: 00:01:00",
            "                    : Duration: 00:01:00, start: 0.000000",
        ]
        for trim in [false, true] {
            var parser = FFmpegProgressParser()
            for line in lookalikes + ["  Duration: 02:00:00.00, start: 0.000000, bitrate: 6000 kb/s"] {
                parser.consumeStderr(trim ? line.trimmingCharacters(in: .whitespaces) : line)
            }
            #expect(parser.durationSeconds == 7_200)
            _ = parser.consumeStdout("out_time_us=60000000")
            let update = parser.consumeStdout("progress=continue")
            #expect((update?.fraction ?? 1) < 0.01, "a minute into two hours")
            #expect(update?.message == "Compressing 0%")
        }
    }

    /// The real capture: the input dump (stderr) comes first, then `-progress` blocks.
    @Test func replaysTheRealCaptureToTheEnd() throws {
        var parser = FFmpegProgressParser()
        for line in try Fixture.lines("ffmpeg-compress.stderr.txt") { parser.consumeStderr(line) }
        #expect(parser.durationSeconds == 15.07)

        let updates = try Fixture.lines("ffmpeg-compress.stdout.txt").compactMap { parser.consumeStdout($0) }
        #expect(updates.count == 2)
        let first = try #require(updates.first)
        #expect(abs((first.fraction ?? 0) - 5.876236 / 15.07) < 0.0001)
        #expect(first.message == "Compressing 38% (11.6×, less than a minute left)")
        #expect(!first.isEnd)
        // The last frame ends a little past the container's duration: clamped, not 100.2%.
        #expect(updates.last == FFmpegProgressUpdate(fraction: 1, speed: 16.8, isEnd: true,
                                                     message: "Compressing 100% (16.8×)"))
    }

    /// 29 s of 100 s is 0.29, and 0.29 * 100 is 28.999… in binary: the row still reads 29%.
    @Test func anExactPercentageIsNotRoundedDownAPoint() {
        var parser = FFmpegProgressParser()
        parser.consumeStderr("  Duration: 00:01:40.00, start: 0.000000, bitrate: 6000 kb/s")
        _ = parser.consumeStdout("out_time_us=29000000")
        #expect(parser.consumeStdout("progress=continue")?.message == "Compressing 29%")
    }

    @Test func unknownValuesGiveAnIndeterminateUpdate() {
        var parser = FFmpegProgressParser()
        parser.consumeStderr("  Duration: 00:10:00.00, start: 0.000000, bitrate: 6000 kb/s")
        #expect(parser.consumeStdout("out_time_us=N/A") == nil)
        #expect(parser.consumeStdout("speed=N/A") == nil)
        #expect(parser.consumeStdout("progress=continue")
            == FFmpegProgressUpdate(fraction: nil, speed: nil, isEnd: false, message: "Compressing"))
    }

    @Test func noDurationMeansNoPercentage() {
        var parser = FFmpegProgressParser()
        _ = parser.consumeStdout("out_time_us=30000000")
        _ = parser.consumeStdout("speed=6x")
        #expect(parser.consumeStdout("progress=continue")?.message == "Compressing (6.0×)")
    }

    @Test func remainingTimeText() {
        #expect(FFmpegProgressParser.remainingText(30) == "less than a minute left")
        #expect(FFmpegProgressParser.remainingText(125) == "about 2 min left")
        #expect(FFmpegProgressParser.remainingText(3_600) == "about 1 h left")
        #expect(FFmpegProgressParser.remainingText(3_900) == "about 1 h 5 min left")
    }

    @Test func errorLinesFromTheRealCaptures() throws {
        #expect(try Fixture.lines("ffmpeg-compress-missing.stderr.txt").allSatisfy(FFmpegProgressParser.isErrorLine))
        #expect(try !Fixture.lines("ffmpeg-compress.stderr.txt").contains(where: FFmpegProgressParser.isErrorLine))
    }

    /// The input dump repeats the VOD's own title and description.
    @Test func metadataIsNeverAnError() {
        #expect(!FFmpegProgressParser.isErrorLine("    title           : Error 404 any% speedrun"))
        #expect(!FFmpegProgressParser.isErrorLine("                    : Error: no errors today"))
        #expect(FFmpegProgressParser.isErrorLine("Unknown encoder 'hevc_videotoolbox'"))
    }
}
