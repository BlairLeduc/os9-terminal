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

    /// A place in the text. `line` is as `Screen.scrolledOff` numbers them, so that it stays
    /// with its text when that scrolls.
    private typealias Place = (x: Int, line: Int)
    private typealias Span = (start: Place, end: Place)
    /// In reading order.
    private var selection: Span?
    /// The part of it that was on the screen, where a program can change it: from which line,
    /// its text, and the size of the screen.
    private var selectedOnScreen = (from: 0, text: "", columns: 0, rows: 0)

    /// `.legacy`, because outside a scroll view an overlay one has no knob.
    private static let scrollerWidth = NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy)
    private let scroller = NSScroller(frame: NSRect(x: 0, y: 0, width: scrollerWidth, height: 100))
    /// What is left of a trackpad's scrolling, less than a line.
    private var partLine: CGFloat = 0

    init(model: TerminalModel) {
        self.model = model
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.textArea)
        setAccessibilityLabel("OS-9 screen")
        scroller.scrollerStyle = .legacy
        scroller.knobStyle = .light
        scroller.isEnabled = true
        scroller.isHidden = true
        scroller.target = self
        scroller.action = #selector(scrollerMoved)
        addSubview(scroller)
        model.onScreenChange = { [weak self] in self?.screenChanged() }
    }
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func becomeFirstResponder() -> Bool { needsDisplay = true; return true }
    override func resignFirstResponder() -> Bool { needsDisplay = true; return true }
    override func accessibilityValue() -> Any? {
        let screen = model.screen, top = -model.linesBack
        return screen.text(from: (0, top), to: (Int.max - 1, top + screen.rows - 1))
    }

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
        if !selectionIsThere { selection = nil }
        updateScroller()
        // As long as NitrOS-9's: 2,305 lines of 63.56 µs (pico-os9's design.md §8 #25).
        let blinks = visibleLines.contains { $0.cells.contains(where: \.blink) }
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

    // MARK: The history

    private var visibleLines: [Screen.Line] {
        let screen = model.screen, top = -model.linesBack
        return (top..<top + screen.rows).map(screen.line)
    }

    override func layout() {
        super.layout()
        let width = Self.scrollerWidth
        scroller.frame = NSRect(x: bounds.maxX - width, y: 0, width: width, height: bounds.height)
    }

    /// It shows for as long as the view is scrolled back.
    private func updateScroller() {
        let screen = model.screen, back = model.linesBack
        scroller.isHidden = back == 0
        guard back > 0 else { return }
        scroller.knobProportion = CGFloat(screen.rows) / CGFloat(screen.historyCount + screen.rows)
        scroller.doubleValue = 1 - Double(back) / Double(screen.historyCount)
    }

    @objc private func scrollerMoved() {
        switch scroller.hitPart {
        case .decrementPage: model.scroll(backPages: 1)
        case .incrementPage: model.scroll(backPages: -1)
        default: model.scroll(toLinesBack: Int(((1 - scroller.doubleValue) * Double(model.screen.historyCount)).rounded()))
        }
    }

    override func scrollWheel(with event: NSEvent) {
        if event.hasPreciseScrollingDeltas {
            if event.phase == .began { partLine = 0 }
            partLine += event.scrollingDeltaY / layoutNow.cell.height
        } else { // a wheel: at least a line for each click
            partLine = event.scrollingDeltaY.rounded(.awayFromZero)
        }
        let lines = partLine.rounded(.towardZero)
        partLine -= lines
        if lines != 0 { model.scroll(back: Int(lines)) }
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
            let margin = CGSize(width: TerminalView.scrollerWidth, height: 8)
            let unit = NSFont.monospacedSystemFont(ofSize: 100, weight: .regular) as CTFont
            var m: [UniChar] = [0x4D], glyph: [CGGlyph] = [0], advance = CGSize.zero
            CTFontGetGlyphsForCharacters(unit, &m, &glyph, 1)
            CTFontGetAdvancesForGlyphs(unit, .horizontal, glyph, &advance, 1)
            let height = CTFontGetAscent(unit) + CTFontGetDescent(unit)
            let points = max(4, 100 * min((size.width - 2 * margin.width) / (advance.width * CGFloat(columns)),
                                          (size.height - 2 * margin.height) / (height * CGFloat(rows))))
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
        // Lines in the history may be from a wider screen than there is now.
        let columns = visibleLines.map(\.cells.count).max()!, rows = model.screen.rows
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
        let screen = model.screen, layout = layoutNow, linesBack = model.linesBack
        func color(_ c: RGB) -> CGColor {
            CGColor(srgbRed: CGFloat(c.red) / 255, green: CGFloat(c.green) / 255, blue: CGFloat(c.blue) / 255, alpha: 1)
        }
        context.setFillColor(color(screen.palette[Int(screen.border)]))
        context.fill(bounds)
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)

        let hasFocus = window?.firstResponder === self && window?.isKeyWindow == true && model.isConnected
        let (cursorX, cursorY) = screen.cursor
        for (y, line) in visibleLines.enumerated() {
            let colors = line.palette.map(color)
            for (x, cell) in line.cells.enumerated() {
                var (fore, back) = (colors[Int(cell.foreground)], colors[Int(cell.background)])
                // The cursor is the whole cell with its colours changed over (L158B).
                let isCursor = screen.cursorIsOn && x == cursorX && y == cursorY + linesBack
                if isCursor, hasFocus { swap(&fore, &back) }
                let box = CGRect(x: layout.origin.x + CGFloat(x) * layout.cell.width,
                                 y: layout.origin.y + CGFloat(y) * layout.cell.height,
                                 width: layout.cell.width, height: layout.cell.height)
                if isSelected((x, screen.scrolledOff - linesBack + y)) {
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

    /// Nothing if the history no longer reaches back that far.
    private func text(of span: Span) -> String {
        let screen = model.screen, end = span.end.line - screen.scrolledOff
        guard span.start.line - screen.scrolledOff >= -screen.historyCount, end < screen.rows else { return "" }
        return screen.text(from: (span.start.x, span.start.line - screen.scrolledOff), to: (span.end.x, end))
    }

    /// What is selected from a line on.
    private func selectedText(from line: Int) -> String {
        guard let selection, selection.end.line >= line else { return "" }
        let start: Place = selection.start.line >= line ? selection.start : (0, line)
        return text(of: (start, selection.end))
    }

    /// Whether what was selected is still what the selection covers.
    private var selectionIsThere: Bool {
        guard let selection else { return true }
        let screen = model.screen, was = selectedOnScreen
        guard selection.start.line >= screen.scrolledOff - screen.historyCount else { return false }
        if selection.end.line >= screen.scrolledOff, (was.columns, was.rows) != (screen.columns, screen.rows) { return false }
        return selectedText(from: was.from) == was.text
    }

    private func isSelected(_ at: Place) -> Bool {
        guard let s = selection else { return false }
        return (s.start.line, s.start.x) <= (at.line, at.x) && (at.line, at.x) <= (s.end.line, s.end.x)
    }

    private func select(_ a: Place, _ b: Place) {
        selection = (a.line, a.x) <= (b.line, b.x) ? (a, b) : (b, a)
        let screen = model.screen
        selectedOnScreen = (screen.scrolledOff, selectedText(from: screen.scrolledOff),
                            screen.columns, screen.rows)
        needsDisplay = true
    }

    private func place(at window: NSPoint) -> Place {
        let p = convert(window, from: nil), layout = layoutNow, screen = model.screen
        let columns = cachedLayout?.columns ?? screen.columns
        let y = min(max(0, Int((p.y - layout.origin.y) / layout.cell.height)), screen.rows - 1)
        return (min(max(0, Int((p.x - layout.origin.x) / layout.cell.width)), columns - 1),
                screen.scrolledOff - model.linesBack + y)
    }

    private var mouseDownPlace: Place = (0, 0)
    private var dragTimer: Timer?

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let at = place(at: event.locationInWindow)
        let cells = model.screen.line(at.line - model.screen.scrolledOff).cells
        mouseDownPlace = at
        selection = nil
        needsDisplay = true
        if event.clickCount == 2 { // the word, which in OS-9 is mostly a path
            guard at.x < cells.count, cells[at.x].code != 0x20 else { return }
            var (from, to) = (at.x, at.x)
            while from > 0, cells[from - 1].code != 0x20 { from -= 1 }
            while to < cells.count - 1, cells[to + 1].code != 0x20 { to += 1 }
            select((from, at.line), (to, at.line))
        } else if event.clickCount > 2 {
            select((0, at.line), (cells.count - 1, at.line))
        }
    }

    override func mouseDragged(with event: NSEvent) {
        drag(to: event.locationInWindow)
        guard dragTimer == nil else { return }
        // Held above or below the view, the mouse scrolls it.
        dragTimer = .scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let window = self.window else { return }
                let mouse = window.mouseLocationOutsideOfEventStream, y = self.convert(mouse, from: nil).y
                guard y < 0 || y > self.bounds.maxY else { return }
                self.model.scroll(back: y < 0 ? 1 : -1)
                self.drag(to: mouse)
            }
        }
    }

    private func drag(to point: NSPoint) { select(mouseDownPlace, place(at: point)) }

    override func mouseUp(with event: NSEvent) {
        dragTimer?.invalidate()
        dragTimer = nil
    }

    override func resetCursorRects() { addCursorRect(bounds.insetBy(dx: Self.scrollerWidth, dy: 0), cursor: .iBeam) }

    /// The history as well.
    override func selectAll(_ sender: Any?) {
        let screen = model.screen
        select((0, screen.scrolledOff - screen.historyCount), (screen.columns - 1, screen.scrolledOff + screen.rows - 1))
    }

    @objc func copy(_ sender: Any?) {
        guard let selection else { return NSSound.beep() }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text(of: selection), forType: .string)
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
