import Foundation

/// Picks the real output path at job start, mirroring the CLI's own `--collision Rename`
/// naming (`name (1).ext`, `name (2).ext`, …) so the app knows the final file for
/// "Show in Finder" before the CLI even starts.
nonisolated enum OutputPathResolver {

    static func resolve(_ url: URL, policy: CollisionPolicy, fileExists: (URL) -> Bool) -> URL {
        guard policy == .rename, fileExists(url) else { return url }

        let directory = url.deletingLastPathComponent()
        let ext = url.pathExtension
        let base = url.deletingPathExtension().lastPathComponent
        var n = 1
        while true {
            let name = ext.isEmpty ? "\(base) (\(n))" : "\(base) (\(n)).\(ext)"
            let candidate = directory.appending(path: name, directoryHint: .notDirectory)
            if !fileExists(candidate) { return candidate }
            n += 1
        }
    }
}
