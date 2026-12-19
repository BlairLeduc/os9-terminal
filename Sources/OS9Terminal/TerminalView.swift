import AppKit
import OS9Display
import SwiftUI

struct TerminalScreen: NSViewRepresentable {
    let model: TerminalModel
    func makeNSView(context: Context) -> TerminalView { TerminalView(model: model) }
    func updateNSView(_ view: TerminalView, context: Context) {}
}

/// Draws the screen as large as fits, with OS-9's border round it, and takes the keys.
final class TerminalView: NSView, NSMenuItemValidation {
    private let model: TerminalModel
    private var blinkIsOff = false
    private var blinkTimer: Timer?

    /// A selection in reading order, from where the mouse went down to where it is.
    private var selection: (start: (x: Int, y: Int), end: (x: Int, y: Int))?
    private var selectedText = ""

    init(model: TerminalModel) {
        self.model = model
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.textArea)
        setAccessibilityLabel("OS-9 screen")
        model.onScreenChange = { [weak self] in self?.screenChanged() }
    }
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func becomeFirstResponder() -> Bool { needsDisplay = true; return true }
    override func resignFirstResponder() -> Bool { needsDisplay = true; return true }
    override func accessibilityValue() -> Any? { text(of: wholeScreen) }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self)
        guard let window else { return }
        window.makeFirstResponder(self)
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(focusChanged), name: name, object: window)
        }
    }
    @objc private func focusChanged() { needsDisplay = true }

    private func screenChanged() {
        if let selection, text(of: selection) != selectedText { self.selection = nil }
        // As long as NitrOS-9's: 2,305 lines of 63.56 µs (pico-os9's design.md §8 #25).
        let blinks = model.screen.cells.contains(where: \.blink)
        if blinks, blinkTimer == nil {
            blinkTimer = .scheduledTimer(withTimeInterval: 0.1465, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.blinkIsOff.toggle()
                    self?.needsDisplay = true
                }
            }
        } else if !blinks {
            blinkTimer?.invalidate()
            blinkTimer = nil
            blinkIsOff = false
        }
        needsDisplay = true
    }

    // MARK: Drawing

    /// Where the cells are, for the view's size and the screen's.
    private struct Layout {
        let font: CTFont
        let cell: CGSize
        let origin: CGPoint
        let baseline: CGFloat
        let glyphs: [CGGlyph]

        init(columns: Int, rows: Int, in size: CGSize, scale: CGFloat) {
            let margin: CGFloat = 8
            let unit = NSFont.monospacedSystemFont(ofSize: 100, weight: .regular) as CTFont
            var m: [UniChar] = [0x4D], glyph: [CGGlyph] = [0], advance = CGSize.zero
            CTFontGetGlyphsForCharacters(unit, &m, &glyph, 1)
            CTFontGetAdvancesForGlyphs(unit, .horizontal, glyph, &advance, 1)
            let height = CTFontGetAscent(unit) + CTFontGetDescent(unit)
            let points = max(4, 100 * min((size.width - 2 * margin) / (advance.width * CGFloat(columns)),
                                          (size.height - 2 * margin) / (height * CGFloat(rows))))
            // Whole pixels, so that backgrounds meet.
            func whole(_ x: CGFloat) -> CGFloat { max(1, (x * scale).rounded(.down)) / scale }
            font = CTFontCreateCopyWithAttributes(unit, points, nil, nil)
            cell = CGSize(width: whole(advance.width * points / 100), height: whole(height * points / 100))
            origin = CGPoint(x: ((size.width - cell.width * CGFloat(columns)) / 2 * scale).rounded() / scale,
                             y: ((size.height - cell.height * CGFloat(rows)) / 2 * scale).rounded() / scale)
            baseline = (CTFontGetAscent(font) * scale).rounded() / scale
            var characters = (UInt8(0)..<128).map { String(Cell(code: $0).character).utf16.first! }
            var found = [CGGlyph](repeating: 0, count: 128)
            CTFontGetGlyphsForCharacters(font, &characters, &found, 128)
            glyphs = found
        }
    }
    private var cachedLayout: (columns: Int, rows: Int, size: CGSize, scale: CGFloat, layout: Layout)?

    private var layoutNow: Layout {
        let (columns, rows) = (model.screen.columns, model.screen.rows)
        let scale = window?.backingScaleFactor ?? 2
        if let c = cachedLayout, c.columns == columns, c.rows == rows, c.size == bounds.size, c.scale == scale {
            return c.layout
        }
        let layout = Layout(columns: columns, rows: rows, in: bounds.size, scale: scale)
        cachedLayout = (columns, rows, bounds.size, scale, layout)
        return layout
    }

    override func draw(_ dirty: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let screen = model.screen, layout = layoutNow
        let colors = screen.palette.map {
            CGColor(srgbRed: CGFloat($0.red) / 255, green: CGFloat($0.green) / 255, blue: CGFloat($0.blue) / 255, alpha: 1)
        }
        context.setFillColor(colors[Int(screen.border)])
        context.fill(bounds)
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)

        let hasFocus = window?.firstResponder === self && window?.isKeyWindow == true && model.isConnected
        let (cursorX, cursorY) = screen.cursor
        for y in 0..<screen.rows {
            for x in 0..<screen.columns {
                let cell = screen[x, y]
                var (fore, back) = (colors[Int(cell.foreground)], colors[Int(cell.background)])
                // The cursor is the whole cell with its colours changed over (L158B).
                let isCursor = screen.cursorIsOn && x == cursorX && y == cursorY
                if isCursor, hasFocus { swap(&fore, &back) }
                let box = CGRect(x: layout.origin.x + CGFloat(x) * layout.cell.width,
                                 y: layout.origin.y + CGFloat(y) * layout.cell.height,
                                 width: layout.cell.width, height: layout.cell.height)
                if isSelected(x, y) {
                    fore = NSColor.selectedTextColor.cgColor
                    back = NSColor.selectedTextBackgroundColor.cgColor
                }
                context.setFillColor(back)
                context.fill(box)
                context.setFillColor(fore)
                if !(cell.blink && blinkIsOff) {
                    if cell.underline {
                        let thickness = max(1, (layout.cell.height / 12).rounded())
                        context.fill(CGRect(x: box.minX, y: box.maxY - 2 * thickness, width: box.width, height: thickness))
                    }
                    if cell.code != 0x20 {
                        var glyph = layout.glyphs[Int(cell.code)]
                        var at = CGPoint(x: box.minX, y: -(box.minY + layout.baseline))
                        context.saveGState()
                        context.textMatrix = .identity
                        context.scaleBy(x: 1, y: -1)
                        CTFontDrawGlyphs(layout.font, &glyph, &at, 1, context)
                        context.restoreGState()
                    }
                }
                if isCursor, !hasFocus {
                    context.setStrokeColor(fore)
                    context.stroke(box.insetBy(dx: 0.5, dy: 0.5), width: 1)
                }
            }
        }
    }

    // MARK: Selecting and copying

    private typealias Span = (start: (x: Int, y: Int), end: (x: Int, y: Int))
    private var wholeScreen: Span { ((0, 0), (model.screen.columns - 1, model.screen.rows - 1)) }

    /// nil if the screen no longer reaches that far.
    private func text(of span: Span) -> String? {
        guard max(span.start.x, span.end.x) < model.screen.columns,
              max(span.start.y, span.end.y) < model.screen.rows else { return nil }
        return model.screen.text(from: span.start, to: span.end)
    }

    private func isSelected(_ x: Int, _ y: Int) -> Bool {
        guard let s = selection else { return false }
        let (a, b) = (s.start.y, s.start.x) <= (s.end.y, s.end.x) ? (s.start, s.end) : (s.end, s.start)
        return (a.y, a.x) <= (y, x) && (y, x) <= (b.y, b.x)
    }

    private func select(_ span: Span?) {
        selection = span
        selectedText = span.flatMap(text) ?? ""
        needsDisplay = true
    }

    private func cell(at event: NSEvent) -> (x: Int, y: Int) {
        let p = convert(event.locationInWindow, from: nil), layout = layoutNow
        return (min(max(0, Int((p.x - layout.origin.x) / layout.cell.width)), model.screen.columns - 1),
                min(max(0, Int((p.y - layout.origin.y) / layout.cell.height)), model.screen.rows - 1))
    }

    private var mouseDownCell = (x: 0, y: 0)

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let at = cell(at: event), last = model.screen.columns - 1
        mouseDownCell = at
        switch event.clickCount {
        case 1: select(nil)
        case 2: // the word, which in OS-9 is mostly a path
            guard model.screen[at.x, at.y].code != 0x20 else { return select(nil) }
            var (from, to) = (at.x, at.x)
            while from > 0, model.screen[from - 1, at.y].code != 0x20 { from -= 1 }
            while to < last, model.screen[to + 1, at.y].code != 0x20 { to += 1 }
            select(((from, at.y), (to, at.y)))
        default: select(((0, at.y), (last, at.y)))
        }
    }

    override func mouseDragged(with event: NSEvent) { select((mouseDownCell, cell(at: event))) }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .iBeam) }

    override func selectAll(_ sender: Any?) { select(wholeScreen) }

    @objc func copy(_ sender: Any?) {
        guard selection != nil else { return NSSound.beep() }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(selectedText, forType: .string)
    }

    @objc func paste(_ sender: Any?) {
        guard let text = NSPasteboard.general.string(forType: .string) else { return NSSound.beep() }
        model.paste(text)
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(copy(_:)): selection != nil
        case #selector(paste(_:)): model.isConnected && model.paste == nil
            && NSPasteboard.general.string(forType: .string) != nil
        default: true
        }
    }

    // MARK: Keys

    private static let keys: [UInt16: Key] = [
        36: .enter, 76: .enter, 51: .backspace, 117: .forwardDelete, 48: .tab, 53: .escape,
        126: .up, 125: .down, 123: .left, 124: .right,
        115: .home, 119: .end, 116: .pageUp, 121: .pageDown, 122: .f1, 120: .f2,
    ]

    /// The byte OS-9 gets for a key of the Mac's.
    static func byte(for event: NSEvent) -> UInt8? {
        let flags = event.modifierFlags
        var modifiers: Modifiers = []
        if flags.contains(.shift) { modifiers.insert(.shift) }
        if flags.contains(.control) { modifiers.insert(.control) }
        if flags.contains(.option) { modifiers.insert(.alt) }
        if let key = keys[event.keyCode] { return KeyMap.byte(for: key, modifiers) }

        // Option is OS-9's Alt, unless the keyboard needs it to type something ASCII, as a
        // British one does for `#`.
        if modifiers == .alt || modifiers == [.alt, .shift], let c = event.characters?.first,
           let byte = KeyMap.byte(for: .character(c)) { return byte }
        // Without its modifiers a dead key is the accent it makes: `^` is there to be typed.
        let typed = flags.contains(.control) || flags.contains(.option) || event.characters?.isEmpty != false
            ? event.charactersIgnoringModifiers : event.characters
        return typed?.first.flatMap { KeyMap.byte(for: .character($0), modifiers) }
    }

    override func keyDown(with event: NSEvent) {
        guard !event.modifierFlags.contains(.command) else { return super.keyDown(with: event) }
        guard let byte = Self.byte(for: event) else { return NSSound.beep() }
        NSCursor.setHiddenUntilMouseMoves(true)
        model.type(byte)
    }
}
