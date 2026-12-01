import Foundation

/// Parses and formats trim times. Accepted input:
/// - plain seconds: `90`, `12.5`
/// - clock time: `1:30` (m:ss), `1:02:03` (h:mm:ss), optional fractional seconds
/// - unit suffixes, alone or combined: `90s`, `2m`, `1h`, `1h2m3s`, `500ms`
nonisolated enum TimeCode {

    /// Seconds, or nil if the text isn't a valid non-negative time. Empty text is nil.
    static func parse(_ text: String) -> Double? {
        let s = text.trimmingCharacters(in: .whitespaces).lowercased()
        guard !s.isEmpty else { return nil }
        if s.contains(":") { return parseClock(s) }
        if let seconds = Double(s), seconds.isFinite, seconds >= 0 { return seconds }
        return parseUnits(s)
    }

    /// `h:mm:ss`, dropping the hour when zero: 75 → "1:15", 3723 → "1:02:03".
    static func format(_ seconds: Double) -> String {
        let total = Int(seconds.rounded(.down))
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0
            ? String(format: "%d:%02d:%02d", h, m, s)
            : String(format: "%d:%02d", m, s)
    }

    /// Longest trim the forms accept: well above Twitch's 48-hour VOD limit, and small enough
    /// that milliseconds always fit in an `Int`.
    static let maxSeconds: Double = 100 * 3600

    /// `#s` for whole seconds, `#ms` otherwise: never a decimal point, so the CLI's number
    /// parsing can't misread one (in some locales `.` is a thousands separator). Out-of-range
    /// values are clamped (validation rejects them first; this must just never trap).
    static func cliArgument(_ seconds: Double) -> String {
        let clamped = seconds.isFinite ? min(max(seconds, 0), maxSeconds) : 0
        let milliseconds = Int((clamped * 1000).rounded())
        return milliseconds.isMultiple(of: 1000) ? "\(milliseconds / 1000)s" : "\(milliseconds)ms"
    }

    private static func parseClock(_ s: String) -> Double? {
        let parts = s.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard (2...3).contains(parts.count) else { return nil }
        guard let secs = Double(parts.last!), secs.isFinite, secs >= 0, secs < 60,
              parts.last!.first?.isNumber == true else { return nil }
        let leading = parts.dropLast().map { Int($0) }
        guard leading.allSatisfy({ $0 != nil && $0! >= 0 }) else { return nil }
        let values = leading.map { $0! }
        if values.count == 1 {
            return Double(values[0]) * 60 + secs                       // m:ss
        }
        guard values[1] < 60 else { return nil }                       // h:mm:ss
        return Double(values[0]) * 3600 + Double(values[1]) * 60 + secs
    }

    private static func parseUnits(_ s: String) -> Double? {
        // Order matters: "ms" must be tried before "m" and "s".
        let units: [(suffix: String, factor: Double)] = [("ms", 0.001), ("h", 3600), ("m", 60), ("s", 1)]
        var rest = Substring(s)
        var total = 0.0
        var matchedAny = false
        while !rest.isEmpty {
            let number = rest.prefix { $0.isNumber || $0 == "." }
            guard !number.isEmpty, let value = Double(number) else { return nil }
            rest = rest.dropFirst(number.count)
            guard let unit = units.first(where: { rest.hasPrefix($0.suffix) }) else { return nil }
            rest = rest.dropFirst(unit.suffix.count)
            total += value * unit.factor
            matchedAny = true
        }
        return matchedAny ? total : nil
    }
}
