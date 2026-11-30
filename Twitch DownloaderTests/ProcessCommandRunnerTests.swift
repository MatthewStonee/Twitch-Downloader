import Darwin
import Foundation
import Testing
@testable import Twitch_Downloader

/// Exercises the real `Process` plumbing with /bin/sh. No network, no CLI.
@Suite("ProcessCommandRunner", .timeLimit(.minutes(1)))
struct ProcessCommandRunnerTests {

    func sh(_ script: String) -> CommandRequest {
        CommandRequest(executableURL: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", script])
    }

    func collect(_ request: CommandRequest, runner: ProcessCommandRunner = ProcessCommandRunner()) async throws -> [CommandEvent] {
        var events: [CommandEvent] = []
        for try await event in runner.run(request) { events.append(event) }
        return events
    }

    @Test func streamsStdoutStderrAndExitCode() async throws {
        let events = try await collect(sh(#"printf '[STATUS] - A 1%%\r[STATUS] - A 2%%\ndone'; printf 'oops\n' >&2; exit 3"#))
        #expect(events.filter { if case .stdout = $0 { true } else { false } }
                == [.stdout("[STATUS] - A 1%"), .stdout("[STATUS] - A 2%"), .stdout("done")])
        #expect(events.contains(.stderr("oops")))
        #expect(events.last == .exited(3))
    }

    @Test func stdinIsClosedSoPromptsDontHang() async throws {
        // `read` gets EOF immediately and fails, like the CLI's collision prompt would.
        let events = try await collect(sh("if read answer; then echo got; else echo eof; fi"))
        #expect(events == [.stdout("eof"), .exited(0)])
    }

    @Test func signalDeathIsReportedShellStyle() async throws {
        // Same mapping that turns the CLI's SIGABRT crash into 134 (SIGTERM avoids a crash report).
        let events = try await collect(sh("kill -TERM $$"))
        #expect(events.last == .exited(143))
    }

    @Test func workingDirectoryAndEnvironmentAreApplied() async throws {
        var request = sh(#"pwd; echo "$TD_TEST""#)
        request.workingDirectory = URL(fileURLWithPath: "/private/tmp")
        request.environment = ["TD_TEST": "hello", "PATH": "/usr/bin:/bin"]
        let events = try await collect(request)
        #expect(events == [.stdout("/private/tmp"), .stdout("hello"), .exited(0)])
    }

    @Test func launchFailureThrows() async {
        let request = CommandRequest(executableURL: URL(fileURLWithPath: "/nonexistent/TwitchDownloaderCLI"), arguments: [])
        await #expect(throws: CommandRunnerError.self) {
            _ = try await collect(request)
        }
    }

    @Test func largeOutputIsNotLost() async throws {
        let events = try await collect(sh("i=0; while [ $i -lt 5000 ]; do echo line$i; i=$((i+1)); done"))
        #expect(events.count == 5001)
        #expect(events[4999] == .stdout("line4999"))
    }

    @Test func cancellingStopsTheProcessAndItsChildren() async throws {
        let runner = ProcessCommandRunner(killGracePeriod: 1)
        // The shell prints its background child's pid, then waits on it.
        let stream = runner.run(sh("sleep 30 & echo $!; wait"))

        let childPID: pid_t = await withThrowingTaskGroup(of: pid_t.self) { group in
            let (pidStream, pidContinuation) = AsyncStream<pid_t>.makeStream()
            group.addTask {
                for try await event in stream {
                    if case .stdout(let line) = event, let pid = pid_t(line) { pidContinuation.yield(pid) }
                }
                return -1
            }
            var iterator = pidStream.makeAsyncIterator()
            let pid = await iterator.next() ?? -1
            group.cancelAll() // cancels the consuming task → runner terminates the tree
            _ = try? await group.next()
            return pid
        }
        #expect(childPID > 0)

        // The child `sleep` must be gone shortly after cancellation.
        let deadline = ContinuousClock.now + .seconds(5)
        while kill(childPID, 0) == 0, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(kill(childPID, 0) != 0, "child process \(childPID) survived cancellation")
    }
}
