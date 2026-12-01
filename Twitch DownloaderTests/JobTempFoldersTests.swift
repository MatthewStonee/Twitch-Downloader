import Foundation
import Testing
@testable import Twitch_Downloader

@Suite("JobTempFolders")
struct JobTempFoldersTests {
    let shared = URL(fileURLWithPath: "/tmp/TwitchDownloaderJobs", isDirectory: true)
    let now = Date(timeIntervalSince1970: 1_000_000)

    func entry(_ name: String, ageHours: Double? = 1) -> JobTempFolders.Entry {
        JobTempFolders.Entry(url: shared.appending(path: name),
                             modified: ageHours.map { now.addingTimeInterval(-$0 * 3600) })
    }

    func stale(_ entries: [JobTempFolders.Entry], alive: Set<pid_t>, own: pid_t = 100) -> [String] {
        JobTempFolders.staleEntries(entries, ownPID: own, now: now, isAlive: { alive.contains($0) })
            .map(\.lastPathComponent)
    }

    @Test func processRootIsNamedAfterThePID() {
        #expect(JobTempFolders.processRoot(in: shared, pid: 4321).path(percentEncoded: false)
                == "/tmp/TwitchDownloaderJobs/4321/")
    }

    @Test func liveInstancesKeepTheirCache() {
        // 200 is another running instance (e.g. the app while `xcodebuild test` launches its host).
        #expect(stale([entry("200"), entry("300")], alive: [200]) == ["300"])
    }

    @Test func ownPIDFolderIsALeftoverFromAReusedPID() {
        #expect(stale([entry("100")], alive: [100], own: 100) == ["100"])
    }

    @Test func legacyJobFoldersGoOnlyOnceTheyAreOld() {
        let recent = entry("6F9619FF-8B86-D011-B42D-00C04FC964FF", ageHours: 2)
        let old = entry("0E984725-C51C-4BF4-9960-E1C80E27ABA0", ageHours: 30)
        let unknownAge = entry("odd", ageHours: nil)
        #expect(stale([recent, old, unknownAge], alive: []) == [old.url.lastPathComponent, "odd"])
    }

    @Test func sweepDeletesOnlyStaleFoldersOnDisk() throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "JobTempFoldersTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        for name in ["200/job-a", "300/job-b"] {
            try FileManager.default.createDirectory(at: root.appending(path: name), withIntermediateDirectories: true)
        }

        JobTempFolders.sweep(shared: root, ownPID: 100, isAlive: { $0 == 200 })

        let left = try FileManager.default.contentsOfDirectory(atPath: root.path(percentEncoded: false))
        #expect(left == ["200"])
    }

    @Test func sweepOfAMissingFolderDoesNothing() {
        JobTempFolders.sweep(shared: URL(fileURLWithPath: "/nonexistent-\(UUID().uuidString)"), isAlive: { _ in false })
    }

    @Test func isProcessAliveForThisProcessAndAnImpossiblePID() {
        #expect(JobTempFolders.isProcessAlive(getpid()))
        #expect(!JobTempFolders.isProcessAlive(99_999_999))
    }
}
