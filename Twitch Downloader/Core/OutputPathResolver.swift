import Foundation

/// Picks the real output path at job start, mirroring the CLI's own `--collision Rename`
/// naming (`name (1).ext`, `name (2).ext`, …) so the app knows the final file for
/// "Show in Finder" before the CLI even starts.
nonisolated enum OutputPathResolver {

    static func resolve(_ url: URL, policy: CollisionPolicy, fileExists: (URL) -> Bool) -> URL {
        guard policy == .rename else { return url }
        return firstFree(url) { fileExists($0) }
    }

    /// `url`, else `name (1).ext`, `name (2).ext`, … : the first one `isTaken` rejects.
    static func firstFree(_ url: URL, isTaken: (URL) -> Bool) -> URL {
        var candidate = url
        var n = 0
        while isTaken(candidate) {
            n += 1
            candidate = numbered(url, n)
        }
        return candidate
    }

    /// `name (n).ext`, as the CLI's `--collision Rename` names it.
    static func numbered(_ url: URL, _ n: Int) -> URL {
        let ext = url.pathExtension
        let base = url.deletingPathExtension().lastPathComponent
        let name = ext.isEmpty ? "\(base) (\(n))" : "\(base) (\(n)).\(ext)"
        return url.deletingLastPathComponent().appending(path: name, directoryHint: .notDirectory)
    }
}
