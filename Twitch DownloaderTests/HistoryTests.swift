import Foundation
import Testing
@testable import Twitch_Downloader

// MARK: - Codable job options

@Suite("JobOptions Codable")
struct JobOptionsCodableTests {
    static let movies = URL(fileURLWithPath: "/Users/me/My Movies")

    static let samples: [JobOptions] = [
        .video(VideoDownloadOptions(videoID: "436785577", outputURL: movies.appending(path: "vod.mp4"),
                                    quality: .named("1080p30"), trimStart: 60, trimEnd: 3723.5)),
        .video(VideoDownloadOptions(videoID: "1", outputURL: movies.appending(path: "a.m4a"), quality: .audioOnly)),
        .video(VideoDownloadOptions(videoID: "2", outputURL: movies.appending(path: "small.mp4"), compression: .small)),
        .clip(ClipDownloadOptions(clipSlug: "BashfulHelpfulSalamanderPrimeMe",
                                  outputURL: movies.appending(path: "XBOX - Breathtaking.mp4"), quality: .worst)),
        .clip(ClipDownloadOptions(clipSlug: "Slug", outputURL: movies.appending(path: "c.mp4"))),
        .chatDownload(ChatDownloadOptions(id: "436785577", outputURL: movies.appending(path: "chat.html"),
                                          trimStart: 0, trimEnd: 120, embedImages: true)),
        .chatRender(ChatRenderOptions(inputURL: movies.appending(path: "chat.json"),
                                      outputURL: movies.appending(path: "render.mp4"),
                                      width: 720, height: 1440, framerate: 60, fontSize: 24,
                                      backgroundColor: "#80112233")),
    ]

    @Test(arguments: samples)
    func roundTrips(_ options: JobOptions) throws {
        let data = try JSONEncoder().encode(options)
        #expect(try JSONDecoder().decode(JobOptions.self, from: data) == options)
    }

    /// Pins the v1 on-disk format. If this fails, an existing history.json would no longer
    /// load: add a migration (or keep new option fields optional) instead of editing this JSON.
    @Test func decodesVersion1Sample() throws {
        let json = #"""
        {
          "version": 1,
          "entries": [
            {
              "id": "6F9619FF-8B86-D011-B42D-00C04FC964FF",
              "title": "Breathtaking",
              "options": { "clip": { "_0": {
                "clipSlug": "BashfulHelpfulSalamanderPrimeMe",
                "outputURL": "file:///Users/me/Movies/XBOX%20-%20Breathtaking.mp4",
                "quality": { "named": { "_0": "720p" } }
              } } },
              "outputPath": "/Users/me/Movies/XBOX - Breathtaking (1).mp4",
              "finishedAt": "2026-11-30T15:20:00Z",
              "outcome": { "completed": {} },
              "commandLine": "TwitchDownloaderCLI clipdownload --id BashfulHelpfulSalamanderPrimeMe"
            },
            {
              "id": "7A2B3C4D-0000-4000-8000-000000000001",
              "title": "E3 2019 Xbox Briefing",
              "options": { "video": { "_0": {
                "videoID": "436785577",
                "outputURL": "file:///tmp/vod.mp4",
                "quality": { "best": {} },
                "trimStart": 60,
                "trimEnd": 75
              } } },
              "outputPath": "/tmp/vod.mp4",
              "finishedAt": "2026-11-30T15:25:30Z",
              "outcome": { "failed": { "_0": "Unable to parse Video ID/URL." } },
              "logTail": ["[ERROR] - Unable to parse Video ID/URL."]
            }
          ]
        }
        """#
        let entries = try HistoryFile.decode(Data(json.utf8))
        #expect(entries.count == 2)

        let clip = entries[0]
        #expect(clip.title == "Breathtaking")
        #expect(clip.outcome == .completed)
        #expect(clip.outputPath == "/Users/me/Movies/XBOX - Breathtaking (1).mp4")
        #expect(clip.options == .clip(ClipDownloadOptions(
            clipSlug: "BashfulHelpfulSalamanderPrimeMe",
            outputURL: URL(fileURLWithPath: "/Users/me/Movies/XBOX - Breathtaking.mp4"),
            quality: .named("720p"))))
        #expect(clip.logTail == nil)

        let vod = entries[1]
        #expect(vod.failureMessage == "Unable to parse Video ID/URL.")
        #expect(vod.options == .video(VideoDownloadOptions(videoID: "436785577", outputURL: URL(fileURLWithPath: "/tmp/vod.mp4"),
                                                          quality: .best, trimStart: 60, trimEnd: 75)))
        #expect(vod.logTail == ["[ERROR] - Unable to parse Video ID/URL."])
        #expect(vod.finishedAt == ISO8601DateFormatter().date(from: "2026-11-30T15:25:30Z"))
        // Written before compression existed: both new optional fields read as absent.
        #expect(entries.allSatisfy { $0.compression == nil })
    }

    /// Pins how compression is stored: the option as a plain string, the savings as two byte counts.
    @Test func decodesCompressionFields() throws {
        let json = #"""
        {
          "version": 1,
          "entries": [
            {
              "id": "7A2B3C4D-0000-4000-8000-000000000002",
              "title": "E3 2019 Xbox Briefing",
              "options": { "video": { "_0": {
                "videoID": "436785577",
                "outputURL": "file:///tmp/vod.mp4",
                "quality": { "best": {} },
                "compression": "balanced"
              } } },
              "outputPath": "/tmp/vod.mp4",
              "finishedAt": "2026-12-07T15:25:30Z",
              "outcome": { "completed": {} },
              "compression": { "originalBytes": 6200000000, "compressedBytes": 2400000000 }
            }
          ]
        }
        """#
        let entry = try #require(try HistoryFile.decode(Data(json.utf8)).first)
        #expect(entry.options == .video(VideoDownloadOptions(videoID: "436785577", outputURL: URL(fileURLWithPath: "/tmp/vod.mp4"),
                                                            compression: .balanced)))
        #expect(entry.compression == CompressionResult(originalBytes: 6_200_000_000, compressedBytes: 2_400_000_000))
        #expect(try HistoryFile.decode(HistoryFile.encode([entry])) == [entry])
    }

    /// Off means absent, so a VOD downloaded without Compress is stored exactly as before.
    @Test func compressionOffIsNotWritten() throws {
        let options = JobOptions.video(VideoDownloadOptions(videoID: "1", outputURL: URL(fileURLWithPath: "/tmp/v.mp4")))
        let json = try #require(String(data: try JSONEncoder().encode(options), encoding: .utf8))
        #expect(!json.contains("compression"))
    }

    @Test func rejectsNewerVersions() {
        #expect(throws: HistoryFile.FormatError.unsupportedVersion(2)) {
            try HistoryFile.decode(Data(#"{"version": 2, "entries": []}"#.utf8))
        }
    }

    @Test func encodeDecodeRoundTrip() throws {
        let entries = JobOptionsCodableTests.samples.enumerated().map { index, options in
            HistoryEntry(id: UUID(), title: "Job \(index)", options: options, outputPath: options.outputURL.path(percentEncoded: false),
                         finishedAt: Date(timeIntervalSince1970: 1_800_000_000 + Double(index)),
                         outcome: index.isMultiple(of: 2) ? .completed : .failed("boom"),
                         commandLine: "cli \(index)", logTail: index.isMultiple(of: 2) ? nil : ["a", "b"])
        }
        #expect(try HistoryFile.decode(HistoryFile.encode(entries)) == entries)
    }
}

// MARK: - Entries from jobs

@MainActor
@Suite("HistoryEntry from DownloadJob")
struct HistoryEntryFromJobTests {
    let clip = JobOptions.clip(ClipDownloadOptions(clipSlug: "Slug", outputURL: URL(fileURLWithPath: "/tmp/out/clip.mp4")))
    let date = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func completedJobKeepsTheRealOutputPath() throws {
        let job = DownloadJob(title: "Breathtaking", options: clip)
        job.markRunning()
        job.retainedOutputURL = URL(fileURLWithPath: "/tmp/out/clip (1).mp4") // resolved by the Rename policy
        job.recordCommand(CommandRequest(executableURL: URL(fileURLWithPath: "/bin/cli"), arguments: ["clipdownload"]))
        job.handle("[STATUS] - Downloading Clip 100%", isStderr: false)
        job.finish(exitCode: 0)

        let entry = try #require(HistoryEntry(job: job, finishedAt: date))
        #expect(entry.id == job.id)
        #expect(entry.outcome == .completed)
        #expect(entry.outputPath == "/tmp/out/clip (1).mp4")
        #expect(entry.options == clip)
        #expect(entry.commandLine == "/bin/cli clipdownload")
        #expect(entry.logTail == nil, "completed entries don't keep logs")
        #expect(entry.sourceLabel == "Clip Slug")
    }

    @Test func failedJobKeepsMessageAndLastLogLines() throws {
        let job = DownloadJob(title: "Dead", options: clip)
        job.markRunning()
        for i in 0..<80 { job.handle("[INFO] - line \(i)", isStderr: false) }
        job.markFailed("TwitchDownloaderCLI crashed")

        let entry = try #require(HistoryEntry(job: job, finishedAt: date))
        #expect(entry.failureMessage == "TwitchDownloaderCLI crashed")
        let tail = try #require(entry.logTail)
        #expect(tail.count == HistoryEntry.logTailLimit)
        #expect(tail.last == "TwitchDownloaderCLI crashed")
        #expect(tail.first == "[INFO] - line 31")
    }

    @Test func unfinishedOrCancelledJobsAreNotRecorded() {
        let queued = DownloadJob(title: "q", options: clip)
        #expect(HistoryEntry(job: queued, finishedAt: date) == nil)

        let running = DownloadJob(title: "r", options: clip)
        running.markRunning()
        #expect(HistoryEntry(job: running, finishedAt: date) == nil)

        let cancelled = DownloadJob(title: "c", options: clip)
        cancelled.markRunning()
        cancelled.markCancelled()
        #expect(HistoryEntry(job: cancelled, finishedAt: date) == nil)
    }

    @Test func sourceLabels() {
        let out = URL(fileURLWithPath: "/tmp/x")
        func label(_ o: JobOptions) -> String {
            HistoryEntry(id: UUID(), title: "", options: o, outputPath: "", finishedAt: date, outcome: .completed).sourceLabel
        }
        #expect(label(.video(.init(videoID: "436785577", outputURL: out))) == "VOD 436785577")
        #expect(label(.chatDownload(.init(id: "436785577", outputURL: out))) == "Chat 436785577")
        #expect(label(.chatRender(.init(inputURL: URL(fileURLWithPath: "/tmp/chat.json"), outputURL: out))) == "Render chat.json")
    }
}

// MARK: - Search

@Suite("History search")
struct HistorySearchTests {
    static func entry(_ title: String, _ path: String, failure: String? = nil) -> HistoryEntry {
        HistoryEntry(id: UUID(), title: title,
                     options: .clip(.init(clipSlug: "Slug\(title.count)", outputURL: URL(fileURLWithPath: path))),
                     outputPath: path, finishedAt: .now, outcome: failure.map { .failed($0) } ?? .completed)
    }

    let entries = [
        entry("Breathtaking", "/Movies/XBOX - Breathtaking.mp4"),
        entry("E3 Briefing", "/Movies/vod.mp4", failure: "Unable to parse Video ID/URL."),
        entry("Chat", "/Downloads/chat.json"),
    ]

    @Test func emptyQueryReturnsEverything() {
        #expect(HistoryEntry.filter(entries, query: "  ").count == 3)
    }

    @Test(arguments: [("breath", ["Breathtaking"]), ("MOVIES", ["Breathtaking", "E3 Briefing"]),
                      ("unable to parse", ["E3 Briefing"]), ("slug4", ["Chat"]), ("nothing", [])])
    func matchesTitlePathSourceAndError(_ query: String, _ titles: [String]) {
        #expect(HistoryEntry.filter(entries, query: query).map(\.title) == titles)
    }

    /// C8: List keeps selected IDs that the search hides; Delete must not remove those.
    @Test func onlyVisibleSelectedEntriesCount() {
        let all = Set(entries.map(\.id))
        #expect(HistoryEntry.visibleSelection(all, in: entries, query: "breath") == [entries[0].id])
        #expect(HistoryEntry.visibleSelection(all, in: entries, query: "") == all)
        #expect(HistoryEntry.visibleSelection([entries[2].id], in: entries, query: "movies").isEmpty)
    }
}

// MARK: - Store

@MainActor
@Suite("HistoryStore")
struct HistoryStoreTests {
    let folder: URL
    let file: URL
    private let clock = TestClock()

    init() {
        folder = FileManager.default.temporaryDirectory.appending(path: "HistoryStoreTests-\(UUID().uuidString)")
        file = folder.appending(path: "nested/history.json")
    }

    func makeStore(limit: Int = 500) -> HistoryStore {
        HistoryStore(fileURL: file, limit: limit, now: clock.next)
    }

    func doneJob(_ title: String) -> DownloadJob {
        let job = DownloadJob(title: title, options: .clip(.init(clipSlug: "Slug", outputURL: URL(fileURLWithPath: "/tmp/\(title).mp4"))))
        job.markRunning()
        job.finish(exitCode: 0)
        return job
    }

    func cleanUp() { try? FileManager.default.removeItem(at: folder) }

    @Test func missingFileLoadsEmptyWithoutError() {
        defer { cleanUp() }
        let store = makeStore()
        store.load()
        #expect(store.entries.isEmpty)
        #expect(store.loadError == nil)
    }

    @Test func recordsPersistAndReloadNewestFirst() {
        defer { cleanUp() }
        let store = makeStore()
        store.load()
        store.record(doneJob("first"))
        store.record(doneJob("second"))
        #expect(store.entries.map(\.title) == ["second", "first"])
        #expect(FileManager.default.fileExists(atPath: file.path(percentEncoded: false)), "creates the folder on first save")

        let reloaded = makeStore()
        reloaded.load()
        #expect(reloaded.entries == store.entries)
    }

    @Test func recordingTheSameJobTwiceReplacesIt() {
        defer { cleanUp() }
        let store = makeStore()
        let job = doneJob("once")
        store.record(job)
        store.record(job)
        #expect(store.entries.count == 1)
    }

    @Test func cancelledJobsAreIgnored() {
        defer { cleanUp() }
        let store = makeStore()
        let job = DownloadJob(title: "c", options: .clip(.init(clipSlug: "S", outputURL: URL(fileURLWithPath: "/tmp/c.mp4"))))
        job.markRunning()
        job.markCancelled()
        store.record(job)
        #expect(store.entries.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: file.path(percentEncoded: false)))
    }

    @Test func trimsToTheLimitDroppingTheOldest() {
        defer { cleanUp() }
        let store = makeStore(limit: 3)
        for name in ["a", "b", "c", "d", "e"] { store.record(doneJob(name)) }
        #expect(store.entries.map(\.title) == ["e", "d", "c"])

        let reloaded = makeStore(limit: 3)
        reloaded.load()
        #expect(reloaded.entries.map(\.title) == ["e", "d", "c"])
    }

    @Test func removeAndClearPersist() {
        defer { cleanUp() }
        let store = makeStore()
        let keep = doneJob("keep"), drop = doneJob("drop")
        store.record(keep)
        store.record(drop)
        store.remove(ids: [drop.id])
        #expect(store.entries.map(\.title) == ["keep"])

        var reloaded = makeStore()
        reloaded.load()
        #expect(reloaded.entries.map(\.title) == ["keep"])

        store.clear()
        reloaded = makeStore()
        reloaded.load()
        #expect(reloaded.entries.isEmpty)
    }

    // MARK: Two instances on one file (A4)

    /// Each instance holds the history it loaded; the last to save used to erase what the
    /// other had recorded.
    @Test func twoInstancesKeepEachOthersEntries() {
        defer { cleanUp() }
        let a = makeStore(), b = makeStore()
        a.load()
        b.load()
        a.record(doneJob("from A"))
        b.record(doneJob("from B"))

        let reloaded = makeStore()
        reloaded.load()
        #expect(reloaded.entries.map(\.title) == ["from B", "from A"])
        #expect(b.entries.map(\.title) == ["from B", "from A"], "saving also picks up the other instance's entries")
    }

    @Test func aRemovalInOneInstanceIsntUndoneByTheOther() {
        defer { cleanUp() }
        let a = makeStore(), b = makeStore()
        let shared = doneJob("shared")
        a.record(shared)
        b.load()
        a.remove(ids: [shared.id])
        b.record(doneJob("later")) // b still has "shared" in memory

        let reloaded = makeStore()
        reloaded.load()
        #expect(reloaded.entries.map(\.title) == ["later"])
    }

    @Test func aClearInOneInstanceIsntUndoneByTheOther() {
        defer { cleanUp() }
        let a = makeStore(), b = makeStore()
        a.record(doneJob("old"))
        b.load()
        b.clear()
        a.record(doneJob("new")) // a still has "old" in memory

        let reloaded = makeStore()
        reloaded.load()
        #expect(reloaded.entries.map(\.title) == ["new"])
    }

    /// Another (newer) build may have rewritten the file in a format this one can't read:
    /// saving must not overwrite it.
    @Test func savingNeverOverwritesAFileItCantRead() throws {
        defer { cleanUp() }
        let store = makeStore()
        store.load()
        let newer = #"{"version": 2, "entries": [], "somethingNew": true}"#
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(newer.utf8).write(to: file)

        store.record(doneJob("x"))
        #expect(try String(contentsOf: file, encoding: .utf8) == newer)
        #expect(store.saveError?.contains("couldn't be read") == true)
        #expect(store.entries.map(\.title) == ["x"], "still shown for this session")
    }

    @Test(arguments: ["not json at all", #"{"version": 99, "entries": []}"#])
    func unreadableFileIsSetAsideNotOverwritten(_ contents: String) throws {
        defer { cleanUp() }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(contents.utf8).write(to: file)

        let store = makeStore()
        store.load()
        #expect(store.entries.isEmpty)
        let message = try #require(store.loadError)
        #expect(message.contains("history.corrupt-"))

        let siblings = try FileManager.default.contentsOfDirectory(atPath: file.deletingLastPathComponent().path(percentEncoded: false))
        let backup = try #require(siblings.first { $0.hasPrefix("history.corrupt-") })
        let saved = try String(contentsOf: file.deletingLastPathComponent().appending(path: backup), encoding: .utf8)
        #expect(saved == contents, "the original bytes are kept")

        // New history starts fresh next to the backup.
        store.record(doneJob("fresh"))
        let reloaded = makeStore()
        reloaded.load()
        #expect(reloaded.entries.map(\.title) == ["fresh"])

        store.dismissLoadError()
        #expect(store.loadError == nil)
    }
}

/// Hands out strictly increasing dates so "newest first" is deterministic.
private final class TestClock: @unchecked Sendable {
    private var current = Date(timeIntervalSince1970: 1_800_000_000)
    func next() -> Date {
        current = current.addingTimeInterval(1)
        return current
    }
}
