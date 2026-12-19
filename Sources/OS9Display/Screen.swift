/// A colour as the CoCo 3 has it: two bits each of red, green and blue.
public struct RGB: Hashable, Sendable {
    public var red, green, blue: UInt8
    public init(_ red: UInt8, _ green: UInt8, _ blue: UInt8) {
        (self.red, self.green, self.blue) = (red, green, blue)
    }
    /// From the GIME's `R1 G1 B1 R0 G0 B0`.
    public init(gime c: UInt8) {
        func level(_ high: UInt8, _ low: UInt8) -> UInt8 { ((c >> high & 1) * 2 + (c >> low & 1)) * 85 }
        self.init(level(5, 2), level(4, 1), level(3, 0))
    }
}

public struct Cell: Equatable, Sendable {
    /// The GIME's 7-bit character, but with `^`, `_` and the grave accent where ASCII has
    /// them. 0-31 are its accented letters and signs: see `character`.
    public var code: UInt8
    /// Palette slots, 0-15.
    public var foreground: UInt8
    public var background: UInt8
    public var underline, blink: Bool

    public init(code: UInt8 = 0x20, foreground: UInt8 = 0, background: UInt8 = 0,
                underline: Bool = false, blink: Bool = false) {
        (self.code, self.foreground, self.background) = (code, foreground, background)
        (self.underline, self.blink) = (underline, blink)
    }

    private static let low = Array("ÇüéâäàåçêëèïîßÄÅóæÆôöøûùØÖÜ§£±°ƒ")
    public var character: Character {
        code < 32 ? Self.low[Int(code)] : Character(UnicodeScalar(code))
    }
}

public struct CellRect: Equatable, Sendable {
    public var x, y, width, height: Int
    public init(x: Int, y: Int, width: Int, height: Int) {
        (self.x, self.y, self.width, self.height) = (x, y, width, height)
    }
}

/// An 80x24 OS-9 text window, and what each display code does to it.
///
/// It follows NitrOS-9's GrfDrv as pico-os9 does (`console_fb.c`, `os9_win.c`), and is
/// tested against the same recordings of NitrOS-9. Where it cannot be the same: nothing
/// goes back to the program, so a code NitrOS-9 would refuse does nothing here, and the
/// program carries on as if it had worked.
public struct Screen: Sendable {
    /// Which colours the numbers 0-15 are, until a program changes them.
    public enum ColorSet: String, CaseIterable, Sendable {
        case picoCalc, coco3
        fileprivate var palette: [RGB] { self == .picoCalc ? Screen.nativePalette : Screen.cocoPalette }
    }

    /// What the screen starts with: white text, on black or on blue.
    public struct Colors: Hashable, Sendable {
        public var colorSet: ColorSet
        public var isBlue: Bool
        public init(_ colorSet: ColorSet = .picoCalc, isBlue: Bool = false) {
            (self.colorSet, self.isBlue) = (colorSet, isBlue)
        }
        public var foreground: UInt8 { colorSet == .picoCalc ? 15 : 0 }
        public var background: UInt8 { isBlue ? 1 : colorSet == .picoCalc ? 0 : 2 }
    }

    /// What `/term` starts with, and any screen of pico-os9's own types (`k_native_pal16`
    /// in its os9_win.c): black to light grey, then dark grey to white.
    fileprivate static let nativePalette = [
        RGB(0x00, 0x00, 0x00), RGB(0x00, 0x44, 0xAA), RGB(0x00, 0xAA, 0x44), RGB(0x00, 0xAA, 0xAA),
        RGB(0xAA, 0x22, 0x22), RGB(0xAA, 0x22, 0xAA), RGB(0xAA, 0x66, 0x00), RGB(0xCC, 0xCC, 0xCC),
        RGB(0x55, 0x55, 0x55), RGB(0x44, 0x99, 0xFF), RGB(0x44, 0xFF, 0x66), RGB(0x44, 0xFF, 0xFF),
        RGB(0xFF, 0x55, 0x55), RGB(0xFF, 0x66, 0xFF), RGB(0xFF, 0xEE, 0x44), RGB(0xFF, 0xFF, 0xFF),
    ]
    /// What a CoCo 3 screen type starts with (`DefPal` in grfdrv.asm): white, blue, black,
    /// green, red, yellow, magenta and cyan, twice.
    fileprivate static let cocoPalette: [RGB] = {
        let eight = [0x3F, 0x09, 0x00, 0x12, 0x24, 0x36, 0x2D, 0x1B].map { RGB(gime: $0) }
        return eight + eight
    }()
    private static let maxOverlays = 32

    /// What an overlay window has of its own, and its parent gets back.
    private struct Window {
        var frame: CellRect
        var area: CellRect
        var x = 0, y = 0
        var foreground: UInt8, background: UInt8
        var reverse = false, underline = false, blink = false
        var cursorOn = true
    }
    private struct Overlay {
        var parent: Window
        var frame: CellRect
        var under: [Cell]?
    }

    public private(set) var columns = 80
    public private(set) var rows = 24
    public private(set) var cells: [Cell] = []
    public private(set) var palette: [RGB]
    /// The palette this type of screen starts with, and `DefPal` brings back.
    private var defaultPalette: [RGB]
    public private(set) var border: UInt8
    /// How many bells have come. The owner rings them.
    public private(set) var bells = 0

    /// For a new window, and so from the next `reset` on.
    public var startColors: Colors

    /// A line of the screen or of the history, with the colours its cells' numbers are.
    public struct Line: Sendable {
        public var cells: [Cell]
        public var palette: [RGB]
    }
    public static let historyLimit = 10_000
    /// What scrolled off the top, oldest first.
    private var history: [Line] = []
    /// How many lines ever scrolled off the top, with those no longer in the history. Line
    /// `y` of the screen is number `scrolledOff + y` for good, wherever it scrolls to.
    public private(set) var scrolledOff = 0

    private var window: Window
    private var overlays: [Overlay] = []
    private var parser = CodeParser()

    public init(colors: Colors = Colors()) {
        startColors = colors
        defaultPalette = colors.colorSet.palette
        palette = defaultPalette
        border = colors.background
        let all = CellRect(x: 0, y: 0, width: 80, height: 24)
        window = Window(frame: all, area: all,
                        foreground: colors.foreground, background: colors.background)
        cells = Array(repeating: blank, count: 80 * 24)
    }

    /// Start again: an empty 80x24 window, its starting colours, and no code half read.
    /// The history stays.
    public mutating func reset() {
        var new = Screen(colors: startColors)
        (new.bells, new.history, new.scrolledOff) = (bells, history, scrolledOff)
        self = new
    }

    public mutating func clearHistory() { history = [] }

    /// Forget a code that was half read, when the rest of it will not come.
    public mutating func dropHalfCode() { parser = CodeParser() }

    // MARK: What to show

    public var cursorIsOn: Bool { window.cursorOn }
    /// Where the cursor is, in cells of the screen.
    public var cursor: (x: Int, y: Int) { (window.area.x + window.x, window.area.y + window.y) }
    public var workingArea: CellRect { window.area }
    public var isMidCode: Bool { parser.isMidCode }

    public subscript(x: Int, y: Int) -> Cell { cells[y * columns + x] }

    /// How many lines there are above the screen.
    public var historyCount: Int { history.count }

    /// A line of the screen, or for `y` below 0 of the history, where -1 is the newest.
    public func line(_ y: Int) -> Line {
        y < 0 ? history[history.count + y]
            : Line(cells: Array(cells[y * columns..<(y + 1) * columns]), palette: palette)
    }

    /// The text from one cell to another in reading order, both included, less the spaces
    /// that end each line. Lines are numbered as for `line`.
    public func text(from a: (x: Int, y: Int), to b: (x: Int, y: Int)) -> String {
        let (start, end) = (a.y, a.x) <= (b.y, b.x) ? (a, b) : (b, a)
        return (start.y...end.y).map { y in
            var line = self.line(y).cells[...]
            if y == end.y { line = line.prefix(end.x + 1) }
            if y == start.y { line = line.dropFirst(start.x) }
            while line.last?.code == 0x20 { line.removeLast() }
            return String(line.map(\.character))
        }.joined(separator: "\n")
    }

    // MARK: What OS-9 sends

    /// Take bytes from OS-9. `printed` gets each byte that was a character or a return, and 0
    /// for any other code, which is how `PasteFeeder` knows OS-9's echo.
    public mutating func feed(_ bytes: some Sequence<UInt8>, printed: ((UInt8) -> Void)? = nil) {
        for byte in bytes {
            guard let code = parser.next(byte) else { continue }
            switch code {
            case .character(let c): printed?(c)
            case .control(0x0D): printed?(0x0D)
            default: printed?(0)
            }
            perform(code)
        }
    }

    private mutating func perform(_ code: DisplayCode) {
        switch code {
        case .character(let c): put(c)
        case .control(let c): control(c)
        case .cursorXY(let x, let y):
            // Off the window, it is ignored (grfdrv.asm L1186). Below $20 wraps, and so is off.
            let column = Int(x &- 0x20), row = Int(y &- 0x20)
            if column < window.area.width, row < window.area.height { (window.x, window.y) = (column, row) }
        case .cursorSwitch(let on): window.cursorOn = on != 0x20
        case .attribute(let c): attribute(c)
        case .escape(let c, let p): escape(c, p)
        }
    }

    private mutating func put(_ byte: UInt8) {
        var cell = Cell(code: Self.shown(byte), foreground: window.foreground,
                        background: window.background, underline: window.underline, blink: window.blink)
        if window.reverse { swap(&cell.foreground, &cell.background) }
        cells[index(window.x, window.y)] = cell
        right()
    }

    /// Which of the GIME's 128 characters a byte shows (docs/design.md §8 #27).
    static func shown(_ byte: UInt8) -> UInt8 {
        var code = byte
        if byte >= 0xC0 {
            code = (byte & 0xDF) &- 0xC1
            if code > 0x19 { code = 0x2E }
        } else if byte >= 0x80 {
            code = (byte & 0xEF) &- 0x90
            if code < 0x1A { code = 0x2E }
        }
        code &= 0x7F
        return code == 0x7F ? 0x5F : code
    }

    private mutating func control(_ code: UInt8) {
        switch code {
        case 0x01: (window.x, window.y) = (0, 0)
        case 0x03: erase(line: window.y, from: 0)
        case 0x04: erase(line: window.y, from: window.x)
        case 0x06: right()
        case 0x07: bells += 1
        case 0x08: // at the start of a line, to the end of the one above (L11F9)
            if window.x > 0 {
                window.x -= 1
            } else if window.y > 0 {
                (window.x, window.y) = (window.area.width - 1, window.y - 1)
            }
        case 0x09: window.y = max(0, window.y - 1)
        case 0x0A: down()
        case 0x0B:
            erase(line: window.y, from: window.x)
            for y in (window.y + 1)..<max(window.y + 1, window.area.height) { erase(line: y, from: 0) }
        case 0x0C: clear()
        case 0x0D: window.x = 0
        default: break
        }
    }

    private mutating func attribute(_ code: UInt8) {
        switch code {
        case 0x20, 0x21: window.reverse = code == 0x20
        case 0x22, 0x23: window.underline = code == 0x22
        case 0x24, 0x25: window.blink = code == 0x24
        case 0x30: // neither this nor the next moves the cursor (L1291, L12C5)
            for y in stride(from: window.area.height - 1, to: window.y, by: -1) { copy(line: y - 1, to: y) }
            erase(line: window.y, from: 0)
        case 0x31: delete(line: window.y)
        default: break
        }
    }

    private mutating func escape(_ code: UInt8, _ p: [UInt8]) {
        func rect(_ i: Int) -> CellRect {
            CellRect(x: Int(p[i]), y: Int(p[i + 1]), width: Int(p[i + 2]), height: Int(p[i + 3]))
        }
        switch code {
        case 0x20: defineWindow(type: p[0], rect(1), p[5], p[6], border: p.count > 7 ? p[7] : nil)
        case 0x22: openOverlay(save: p[0] != 0, rect(1), p[5], p[6])
        case 0x23: closeOverlay()
        case 0x24: endWindow()
        case 0x25: setWorkingArea(rect(0))
        case 0x30: palette = defaultPalette
        case 0x31: palette[Int(p[0] & 15)] = RGB(gime: p[1])
        case 0x32: window.foreground = p[0] & 15
        case 0x33: window.background = p[0] & 15
        case 0x34: border = p[0] & 15
        case 0x60: if p[0] < 16 { palette[Int(p[0])] = RGB(p[1], p[2], p[3]) }
        default: break // graphics, which a text window has none of, and Select
        }
    }

    // MARK: Windows

    /// The size of a screen of each type. The graphics types are here as well, for the text
    /// programs put on them.
    private static func size(ofType type: UInt8) -> (columns: Int, rows: Int)? {
        switch type {
        case 0x01, 0x06, 0x08: (40, 24)
        case 0x02, 0x05, 0x07: (80, 24)
        case 0x10, 0x14...0x16: (40, 32) // pico-os9's own, from here on
        case 0x11: (53, 32)
        case 0x12: (64, 32)
        case 0x13: (80, 32)
        default: nil
        }
    }

    /// `DWSet`. NitrOS-9 refuses a second one before a `DWEnd`; this takes it, because a
    /// program that stopped without its `DWEnd` would otherwise spoil the next one.
    private mutating func defineWindow(type: UInt8, _ asked: CellRect, _ fore: UInt8, _ back: UInt8,
                                       border newBorder: UInt8?) {
        var frame = asked
        let onThisScreen = type == 0x00 || type == 0xFF
        guard var size = onThisScreen ? (columns, rows) : Self.size(ofType: type) else { return }
        if size.rows == 24, frame.y + frame.height == 25, !onThisScreen {
            // A graphics screen may have 25 rows (L01E0). pico-os9 takes 25 for 24 on text.
            if type >= 5 { size.rows = 25 } else if frame.y == 0 { frame.height = 24 }
        }
        guard frame.width > 0, frame.height > 0, frame.x + frame.width <= size.columns,
              frame.y + frame.height <= size.rows else { return }

        overlays = []
        window = Window(frame: frame, area: frame, foreground: fore & 15, background: back & 15)
        if !onThisScreen {
            (columns, rows) = size
            defaultPalette = (type >= 0x10 ? ColorSet.picoCalc : .coco3).palette
            palette = defaultPalette
            border = (newBorder ?? back) & 15
            // What no window covers (L0335).
            cells = Array(repeating: Cell(background: back & 15), count: columns * rows)
        }
        clear()
    }

    /// `DWEnd`: back to the window there was before any `DWSet`.
    private mutating func endWindow() {
        reset()
    }

    /// `OWSet`. Its size is checked against the device window (L049D), and its place is in
    /// that window's working area (L04CC), whatever overlays there are already.
    private mutating func openOverlay(save: Bool, _ asked: CellRect, _ fore: UInt8, _ back: UInt8) {
        let root = overlays.first?.parent ?? window
        guard overlays.count < Self.maxOverlays, asked.width > 0, asked.height > 0,
              asked.x + asked.width <= root.frame.width,
              asked.y + asked.height <= root.frame.height else { return }
        var frame = asked
        frame.x += root.area.x
        frame.y += root.area.y
        guard frame.x < columns, frame.y < rows else { return }
        frame.width = min(frame.width, columns - frame.x)
        frame.height = min(frame.height, rows - frame.y)

        overlays.append(Overlay(parent: window, frame: frame, under: save ? copyCells(frame) : nil))
        window.frame = frame
        window.area = frame
        (window.x, window.y) = (0, 0)
        (window.foreground, window.background) = (fore & 15, back & 15)
        if save { clear() } // only then (L046A)
    }

    private mutating func closeOverlay() {
        guard let overlay = overlays.popLast() else { return }
        if let under = overlay.under {
            for y in 0..<overlay.frame.height {
                let at = (overlay.frame.y + y) * columns + overlay.frame.x
                let width = overlay.frame.width
                cells.replaceSubrange(at..<at + width, with: under[y * width..<(y + 1) * width])
            }
        }
        window = overlay.parent
    }

    private func copyCells(_ r: CellRect) -> [Cell] {
        (r.y..<r.y + r.height).flatMap { cells[$0 * columns + r.x..<$0 * columns + r.x + r.width] }
    }

    /// `CWArea`, in cells of the window or overlay.
    private mutating func setWorkingArea(_ r: CellRect) {
        guard r.width > 0, r.height > 0, r.x + r.width <= window.frame.width,
              r.y + r.height <= window.frame.height else { return }
        window.area = CellRect(x: window.frame.x + r.x, y: window.frame.y + r.y,
                               width: r.width, height: r.height)
        (window.x, window.y) = (0, 0)
    }

    // MARK: Cells, by column and line of the working area

    /// What is erased has the colours as they are, and no reverse, underline or blink.
    private var blank: Cell { Cell(foreground: window.foreground, background: window.background) }

    private func index(_ x: Int, _ y: Int) -> Int {
        (window.area.y + y) * columns + window.area.x + x
    }

    private mutating func erase(line y: Int, from x: Int) {
        for i in index(x, y)..<index(window.area.width, y) { cells[i] = blank }
    }

    private mutating func copy(line from: Int, to: Int) {
        for x in 0..<window.area.width { cells[index(x, to)] = cells[index(x, from)] }
    }

    private mutating func delete(line: Int) {
        for y in line..<window.area.height - 1 { copy(line: y + 1, to: y) }
        erase(line: window.area.height - 1, from: 0)
    }

    private mutating func clear() {
        for y in 0..<window.area.height { erase(line: y, from: 0) }
        (window.x, window.y) = (0, 0)
    }

    private mutating func right() {
        if window.x + 1 < window.area.width {
            window.x += 1
        } else {
            window.x = 0
            down()
        }
    }

    /// The column stays: OS-9 sends a carriage return as well.
    private mutating func down() {
        guard window.y + 1 == window.area.height else { return window.y += 1 }
        keepTopLine()
        delete(line: 0)
    }

    /// Only what leaves the top of the screen is history, and not what scrolls in an overlay
    /// or in part of the width.
    private mutating func keepTopLine() {
        guard overlays.isEmpty, window.area.x == 0, window.area.y == 0, window.area.width == columns else { return }
        // Many at a time, since all the rest move up.
        if history.count == Self.historyLimit { history.removeFirst(Self.historyLimit / 10) }
        history.append(line(0))
        scrolledOff += 1
    }
}
