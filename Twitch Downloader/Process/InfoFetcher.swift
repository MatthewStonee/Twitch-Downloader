import Foundation

nonisolated enum InfoFetchError: LocalizedError, Equatable {
    case cliError(String)
    case crashed

    var errorDescription: String? {
        switch self {
        case .cliError(let message): message
        case .crashed: "TwitchDownloaderCLI couldn't load this video. It may have been deleted or made private."
        }
    }
}

/// Runs `TwitchDownloaderCLI info` and parses title, duration and qualities.
nonisolated struct InfoFetcher: Sendable {
    var runner: any CommandRunner

    func fetch(_ id: TwitchID, cliURL: URL) async throws -> MediaInfo {
        let request = CommandRequest(
            executableURL: cliURL,
            arguments: CLIArgumentBuilder.info(id: id.value),
            workingDirectory: FileManager.default.temporaryDirectory
        )
        var stdout: [String] = []
        var lastError: String?
        var exitCode: Int32?

        for try await event in runner.run(request) {
            switch event {
            case .stdout(let line):
                stdout.append(line)
                if case .error(let message) = ProgressParser.parse(line) { lastError = message }
            case .stderr:
                break
            case .exited(let code):
                exitCode = code
            }
        }
        try Task.checkCancellation()

        switch exitCode {
        case 0: return try InfoParser.parse(stdout.joined(separator: "\n"), for: id)
        case 134: throw InfoFetchError.crashed
        default: throw InfoFetchError.cliError(lastError ?? "TwitchDownloaderCLI info failed (exit \(exitCode.map(String.init) ?? "?")).")
        }
    }
}
