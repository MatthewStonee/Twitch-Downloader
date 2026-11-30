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
        guard let environment, environment.queue.isBusy, !environment.isUITesting else { return .terminateNow }

        let queued = environment.queue.jobs.filter { $0.status == .queued }.count
        let alert = NSAlert()
        alert.messageText = "A download is still running"
        alert.informativeText = queued > 0
            ? "Quitting cancels it and \(queued) queued job\(queued == 1 ? "" : "s")."
            : "Quitting cancels it."
        alert.addButton(withTitle: "Quit")
        alert.addButton(withTitle: "Keep Running")
        return alert.runModal() == .alertFirstButtonReturn ? .terminateNow : .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        environment?.queue.cancelAllForTermination()
    }
}
