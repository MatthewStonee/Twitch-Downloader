import Foundation

/// The CLI takes colors as `#RRGGBB` or `#AARRGGBB` (alpha first).
nonisolated enum HexColor {

    struct RGBA: Equatable, Sendable {
        var red: Double, green: Double, blue: Double, alpha: Double
    }

    static func isValid(_ text: String) -> Bool {
        components(text) != nil
    }

    /// Opaque colors become `#RRGGBB`; translucent ones `#AARRGGBB`.
    static func string(red: Double, green: Double, blue: Double, alpha: Double = 1) -> String {
        func byte(_ v: Double) -> Int { Int((min(max(v, 0), 1) * 255).rounded()) }
        let a = byte(alpha)
        if a == 255 {
            return String(format: "#%02X%02X%02X", byte(red), byte(green), byte(blue))
        }
        return String(format: "#%02X%02X%02X%02X", a, byte(red), byte(green), byte(blue))
    }

    static func components(_ text: String) -> RGBA? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("#") else { return nil }
        let hex = trimmed.dropFirst()
        guard hex.count == 6 || hex.count == 8,
              hex.allSatisfy(\.isHexDigit),
              let value = UInt32(hex, radix: 16) else { return nil }

        func channel(_ shift: UInt32) -> Double { Double((value >> shift) & 0xFF) / 255 }
        if hex.count == 6 {
            return RGBA(red: channel(16), green: channel(8), blue: channel(0), alpha: 1)
        }
        return RGBA(red: channel(16), green: channel(8), blue: channel(0), alpha: channel(24))
    }
}
