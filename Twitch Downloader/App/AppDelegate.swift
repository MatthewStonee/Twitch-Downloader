import AppKit

/// Quitting doesn't kill child processes on macOS, so a running TwitchDownloaderCLI would
/// keep going after the app is gone. Ask first, then cancel everything on the way out.
final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var environment: AppEnvironment?

    func applicationWillFinishLaunching(_ notification: Notification) {
        let process = ProcessInfo.processInfo
        if process.arguments.contains("-UITestMode"), let name = process.environment["TD_TEST_APPEARANCE"] {
            NSApp.appearance = NSAppearance(named: NSAppearance.Name(rawValue: name))
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let environment, !environment.isUITesting else { return .terminateNow }
        let queue = environment.queue
        if queue.isBusy, !confirmQuit(queue) { return .terminateCancel }
        // Stop everything here rather than in `applicationWillTerminate`: if the running job's
        // files can't be put right (a locked file, say), the app can still say where they are.
        return queue.stopForQuit(ask: askAboutFiles) ? .terminateNow : .terminateCancel
    }

    /// Covers quits that skip `applicationShouldTerminate`'s work (UI-test mode). After
    /// `stopForQuit` it does nothing.
    func applicationWillTerminate(_ notification: Notification) {
        environment?.queue.cancelAllForTermination()
    }

    private func confirmQuit(_ queue: JobQueue) -> Bool {
        let queued = queue.jobs.filter { $0.status == .queued }.count
        let alert = NSAlert()
        alert.messageText = "A download is still running"
        alert.informativeText = queued > 0
            ? "Quitting cancels it and \(queued) queued job\(queued == 1 ? "" : "s")."
            : "Quitting cancels it."
        alert.addButton(withTitle: "Quit")
        alert.addButton(withTitle: "Keep Running")
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// Quitting stopped the running job but couldn't finish with its files. `problems` name the
    /// exact paths left behind.
    private func askAboutFiles(_ problems: [String]) -> JobQueue.QuitChoice {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "The download's files need attention"
        alert.informativeText = problems.joined(separator: "\n\n")
            + "\n\nRetry after addressing the problem, or stay open to recover the files. Quit Anyway "
            + "leaves the files where they are and records the problem in History."
        alert.addButton(withTitle: "Retry")
        alert.addButton(withTitle: "Stay Open").keyEquivalent = "\u{1b}"
        alert.addButton(withTitle: "Quit Anyway")
        return switch alert.runModal() {
        case .alertFirstButtonReturn: .retry
        case .alertSecondButtonReturn: .stayOpen
        default: .quitAnyway
        }
    }
}
