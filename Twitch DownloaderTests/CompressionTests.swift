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
