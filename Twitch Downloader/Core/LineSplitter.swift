import Foundation

/// Accumulates raw pipe bytes and returns complete lines.
///
/// The CLI redraws percent updates on one terminal line with `\r`, so `\r`, `\n` and
/// `\r\n` all end a line. Splitting happens on bytes, which is safe for UTF-8 because
/// those bytes never occur inside a multi-byte sequence. A CRLF pair counts as one
/// break; other empty lines (e.g. `\n\r`) are returned as "" and left to the caller.
nonisolated struct LineSplitter: Sendable {
    private var buffer: [UInt8] = []
    private var lastByteWasCR = false

    init() {}

    mutating func append(_ data: Data) -> [String] {
        var lines: [String] = []
        for byte in data {
            switch byte {
            case 0x0D: // \r
                lines.append(takeLine())
                lastByteWasCR = true
            case 0x0A: // \n
                if lastByteWasCR {
                    lastByteWasCR = false // second half of \r\n: already emitted
                } else {
                    lines.append(takeLine())
                }
            default:
                buffer.append(byte)
                lastByteWasCR = false
            }
        }
        return lines
    }

    /// Returns any trailing text that wasn't terminated by a newline.
    mutating func finish() -> [String] {
        lastByteWasCR = false
        return buffer.isEmpty ? [] : [takeLine()]
    }

    private mutating func takeLine() -> String {
        defer { buffer.removeAll(keepingCapacity: true) }
        return String(decoding: buffer, as: UTF8.self)
    }
}
