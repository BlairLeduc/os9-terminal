import Foundation

/// Gives a paste to OS-9 no faster than its programs read it.
///
/// `/t1` has no flow control of any kind. SCF keeps 256 bytes that no program has read yet
/// (pico-os9's `OS9_SCF_RX_SIZE`) and drops the rest without a word, so no fixed speed is
/// safe: a command that runs for a minute reads nothing for a minute. What does tell is the
/// echo, which SCF sends as a program reads a line and not as it arrives. So one line goes
/// at a time, and the next when that one has come back.
public struct PasteFeeder: Sendable {
    /// What is sent without its echo: well under SCF's 256, to leave room for typing.
    static let chunkLimit = 120

    private enum Echo {
        case nothing
        /// The text of a line, and whether the piece has the line's end. If it has, the
        /// text only counts when something else than text comes next: the "-" in "-rw" is
        /// not the echo of a line that is just "-".
        case text([UInt8], lineEnds: Bool)
        /// For a piece that is only blank lines. Their echo is the same prompt again and
        /// again, so a return counts if its line is the same as the one before. Those in
        /// the output of a command mostly are not.
        case returns(Int)
    }
    private var chunks: ArraySlice<[UInt8]>
    private let total: Int
    private var sent = 0
    private var awaited = Echo.nothing
    private var seen: [UInt8] = []
    private var lineBefore: [UInt8]?

    /// nil if there is nothing in `text` that OS-9 can be given.
    public init?(_ text: String) {
        let bytes = Self.bytes(of: text)
        guard !bytes.isEmpty else { return nil }
        // A short one fits as it is, which lets it into a program that does not echo.
        chunks = bytes.count <= Self.chunkLimit ? [bytes] : Self.split(bytes)[...]
        total = bytes.count
    }

    public var isFinished: Bool {
        if case .nothing = awaited { return chunks.isEmpty }
        return false
    }
    public var progress: Double { Double(sent) / Double(total) }

    /// The first bytes to send.
    public mutating func start() -> [UInt8] { advance() }

    /// Take a character or a return that OS-9 printed, or 0 for any other display code. The
    /// result is what to send now, which is mostly nothing.
    public mutating func received(_ byte: UInt8) -> [UInt8] {
        switch awaited {
        case .nothing: return []
        case .returns(let left):
            if byte >= 0x20 {
                seen.append(byte)
                if seen.count > 255 { seen.removeFirst() }
            }
            guard byte == 0x0D else { return [] }
            defer { seen = [] }
            let isSame = seen == lineBefore
            lineBefore = seen
            guard isSame else { return [] }
            if left <= 1 { return advance() }
            awaited = .returns(left - 1)
            return []
        case .text(let text, let lineEnds):
            guard byte >= 0x20 else { return lineEnds && seen == text ? advance() : [] }
            // T/S Edit draws a space where its cursor was.
            if lineEnds, byte == 0x20, seen == text { return [] }
            seen.append(Self.upper(byte)) // `tmode upc` echoes in capitals
            if seen.count > text.count { seen.removeFirst() }
            return !lineEnds && seen == text ? advance() : []
        }
    }

    /// Send the next piece with no echo to say that it is safe.
    public mutating func skipEcho() -> [UInt8] { advance() }

    private mutating func advance() -> [UInt8] {
        seen = []
        lineBefore = nil
        awaited = .nothing
        guard let chunk = chunks.popFirst() else { return [] }
        sent += chunk.count
        // After the last piece there is nothing to wait for. The first two blank lines of a
        // piece have no line to match, since the prompt may have been half read by now.
        if !chunks.isEmpty {
            let text = chunk.filter { $0 != 0x0D }.map(Self.upper)
            awaited = text.isEmpty ? .returns(chunk.count - 2) : .text(text, lineEnds: chunk.last == 0x0D)
        }
        return chunk
    }

    private static func upper(_ c: UInt8) -> UInt8 { (0x61...0x7A).contains(c) ? c - 0x20 : c }

    /// Each piece ends with a line, or at the limit. Blank lines go in front of the next one
    /// that is not, so that nearly every piece has text in it to look for.
    static func split(_ bytes: [UInt8]) -> [[UInt8]] {
        var pieces: [[UInt8]] = [], piece: [UInt8] = [], hasText = false
        for byte in bytes {
            piece.append(byte)
            if byte != 0x0D { hasText = true }
            if piece.count == chunkLimit || (byte == 0x0D && hasText) {
                pieces.append(piece)
                (piece, hasText) = ([], false)
            }
        }
        if !piece.isEmpty { pieces.append(piece) }
        return pieces
    }

    /// The text in OS-9's terms: ASCII, with returns between lines. No control character
    /// gets through, since pasted ones would be signals, end of file or editing keys. A tab
    /// is a cursor key too, and becomes spaces.
    public static func bytes(of text: String) -> [UInt8] {
        var out: [UInt8] = [], column = 0
        for c in text.precomposedStringWithCompatibilityMapping {
            switch c {
            case "\r", "\n", "\r\n", "\u{2028}", "\u{2029}":
                out.append(0x0D)
                column = 0
                continue
            case "\t":
                let spaces = 8 - column % 8
                out += Array(repeating: 0x20, count: spaces)
                column += spaces
                continue
            case "‘", "’": out.append(0x27)
            case "“", "”": out.append(0x22)
            case "–", "—", "−": out.append(0x2D)
            default:
                if let ascii = c.asciiValue {
                    guard (0x20...0x7E).contains(ascii) else { continue }
                    out.append(ascii)
                } else {
                    let plain = String(c).folding(options: .diacriticInsensitive, locale: nil)
                    let ascii = plain.utf8.filter { (0x20...0x7E).contains($0) }
                    out += ascii.isEmpty ? [0x3F] : ascii
                }
            }
            column += 1
        }
        return out
    }
}
