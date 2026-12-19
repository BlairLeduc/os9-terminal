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
        case text(TextEcho, lineEnds: Bool)
        /// For a piece that is only blank lines. Their echo is the same prompt again and
        /// again, so a return counts if its line is the same as the one before. Those in
        /// the output of a command mostly are not.
        case returns(Int)
    }

    /// How much of a text has been echoed.
    ///
    /// A line longer than a program reads at once comes to it in parts, and it may print
    /// something for each: `build`, which takes some 127 characters, its "? ". So the echo
    /// of a long piece may be in up to three runs with other output between them. That is
    /// still 20 characters in a row at the least, which is not there by chance.
    private struct TextEcho {
        static let splitsFrom = 59
        let text: [UInt8]
        /// For each number of breaks, the lengths of text echoed up to the last byte.
        private var now: [Set<Int>]
        /// The same, for where any run before ended.
        private var ended: [Set<Int>]
        private(set) var isComplete = false

        init(_ text: [UInt8]) {
            self.text = text
            now = Array(repeating: [], count: text.count >= Self.splitsFrom ? 3 : 1)
            ended = now
        }

        mutating func received(_ byte: UInt8) {
            // Other output may come between a long piece and its return as well.
            isComplete = isComplete && now.count > 1
            for breaks in now.indices.reversed() {
                let from = now[breaks].union(breaks == 0 ? [0] : ended[breaks - 1])
                ended[breaks].formUnion(now[breaks])
                now[breaks] = Set(from.filter { $0 < text.count && text[$0] == byte }.map { $0 + 1 })
                if now[breaks].contains(text.count) { isComplete = true }
            }
        }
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
        case .text(var echo, let lineEnds):
            guard byte >= 0x20 else { return lineEnds && echo.isComplete ? advance() : [] }
            // T/S Edit draws a space where its cursor was.
            if lineEnds, byte == 0x20, echo.isComplete { return [] }
            awaited = .nothing // or the sets would be copied
            echo.received(Self.upper(byte)) // `tmode upc` echoes in capitals
            awaited = .text(echo, lineEnds: lineEnds)
            return !lineEnds && echo.isComplete ? advance() : []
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
            awaited = text.isEmpty ? .returns(chunk.count - 2) : .text(TextEcho(text), lineEnds: chunk.last == 0x0D)
        }
        return chunk
    }

    private static func upper(_ c: UInt8) -> UInt8 { (0x61...0x7A).contains(c) ? c - 0x20 : c }

    /// Each piece ends with a line, or is part of one that is over the limit. Blank lines go
    /// in front of the next one that is not, so that nearly every piece has text to look for.
    static func split(_ bytes: [UInt8]) -> [[UInt8]] {
        var pieces: [[UInt8]] = [], blanks: [UInt8] = []
        var lines = bytes.split(separator: 0x0D, omittingEmptySubsequences: false).map { $0 + [0x0D] }
        lines[lines.count - 1].removeLast() // what follows the last return has none
        for line in lines where !line.isEmpty {
            if line == [0x0D] {
                blanks.append(0x0D)
                if blanks.count == chunkLimit {
                    pieces.append(blanks)
                    blanks = []
                }
                continue
            }
            // Alone, blank lines need to be three: see `advance`.
            if blanks.count > 2, blanks.count + line.count > chunkLimit {
                pieces.append(blanks)
                blanks = []
            }
            // Parts of the same size, since a short one at the end would be easy to mistake.
            var rest = (blanks + line)[...]
            blanks = []
            for left in stride(from: (rest.count + chunkLimit - 1) / chunkLimit, to: 0, by: -1) {
                let size = (rest.count + left - 1) / left
                pieces.append(Array(rest.prefix(size)))
                rest = rest.dropFirst(size)
            }
        }
        return blanks.isEmpty ? pieces : pieces + [blanks]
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
