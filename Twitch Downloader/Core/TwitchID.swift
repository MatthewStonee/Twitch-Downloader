import Foundation

/// A Twitch VOD id or clip slug, parsed from whatever the user pasted.
nonisolated enum TwitchID: Equatable, Sendable {
    case vod(String)
    case clip(String)

    var value: String {
        switch self {
        case .vod(let id): id
        case .clip(let slug): slug
        }
    }

    /// Accepts:
    /// - a bare VOD id (`612942303`) or clip slug (`BashfulHelpfulSalamanderPrimeMe`)
    /// - `twitch.tv/videos/<id>` (with or without scheme, `www.` or `m.`)
    /// - `twitch.tv/<channel>/v/<id>` (old VOD links)
    /// - `twitch.tv/<channel>/clip/<slug>`
    /// - `clips.twitch.tv/<slug>` and `clips.twitch.tv/embed?clip=<slug>`
    static func parse(_ input: String) -> TwitchID? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }

        if isVODID(text) { return .vod(text) }
        if !text.contains("/") && !text.contains(".") {
            return isClipSlug(text) ? .clip(text) : nil
        }
        return parseURL(text)
    }

    private static func parseURL(_ text: String) -> TwitchID? {
        let withScheme = text.contains("://") ? text : "https://" + text
        guard let components = URLComponents(string: withScheme),
              let scheme = components.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = components.host?.lowercased()
        else { return nil }

        let path = components.path.split(separator: "/").map(String.init)

        switch host {
        case "twitch.tv", "www.twitch.tv", "m.twitch.tv":
            if path.count >= 2, path[0] == "videos", isVODID(path[1]) {
                return .vod(path[1])
            }
            if path.count >= 3, path[1] == "v", isVODID(path[2]) {
                return .vod(path[2])
            }
            if path.count >= 3, path[1] == "clip", isClipSlug(path[2]) {
                return .clip(path[2])
            }
            return nil

        case "clips.twitch.tv":
            if path.first == "embed" {
                let slug = components.queryItems?.first(where: { $0.name == "clip" })?.value ?? ""
                return isClipSlug(slug) ? .clip(slug) : nil
            }
            if path.count == 1, isClipSlug(path[0]) { return .clip(path[0]) }
            return nil

        default:
            return nil
        }
    }

    private static func isVODID(_ s: String) -> Bool {
        (1...15).contains(s.count) && s.allSatisfy(\.isASCIIDigit)
    }

    /// Slugs are CamelCase words, optionally followed by `-` and a random suffix.
    /// Must contain at least one letter so plain numbers stay VOD ids.
    private static func isClipSlug(_ s: String) -> Bool {
        s.count >= 3 && s.count <= 100
            && s.allSatisfy { $0.isASCIILetterOrDigit || $0 == "-" || $0 == "_" }
            && s.contains(where: \.isLetter)
    }
}

private extension Character {
    nonisolated var isASCIIDigit: Bool { isASCII && isNumber }
    nonisolated var isASCIILetterOrDigit: Bool { isASCII && (isLetter || isNumber) }
}
