import Testing
@testable import OS9Display

/// What the recordings do not reach, and this terminal's own choices.
@Suite struct ScreenTests {
    private func screen(_ parts: [UInt8]...) -> Screen {
        var s = Screen()
        for p in parts { s.feed(p) }
        return s
    }
    private func line(_ s: Screen, _ y: Int) -> String {
        s.text(from: (0, y), to: (s.columns - 1, y))
    }

    @Test func shellOutput() {
        // As `/t1` sends it: the shell's nulls, and a line feed after each return.
        let s = screen(Array("\r\n\0\0\0\0{t1|02}/dd:dir\r\n\0\0".utf8))
        #expect(line(s, 1) == "{t1|02}/dd:dir")
        #expect(s.cursor == (0, 2))
    }

    @Test func backspaceEchoRubsOut() {
        let s = screen(Array("dirx".utf8), [8, 0x20, 8])
        #expect(line(s, 0) == "dir")
        #expect(s.cursor == (3, 0))
    }

    @Test func lineFeedKeepsTheColumnAndScrollsAtTheBottom() {
        var s = screen(Array("top\r\nnext".utf8), [0x0A])
        #expect(s.cursor == (4, 2))
        s.feed(Array(repeating: 0x0A, count: 22))
        #expect(s.cursor == (4, 23))
        #expect(line(s, 0) == "next")
    }

    @Test func whatScrollsOffIsKept() {
        func newest(_ s: Screen, _ count: Int = 1) -> String { s.text(from: (0, -count), to: (79, -1)) }
        var s = screen(Array("one  \r\ntwo\r\n".utf8), Array(repeating: 0x0A, count: 22))
        #expect(s.historyCount == 1 && s.scrolledOff == 1 && newest(s) == "one")
        s.feed([0x0A])
        #expect(newest(s, 2) == "one\ntwo")
        #expect(s.text(from: (1, -2), to: (1, -1)) == "ne\ntw")

        // With the colours it had, whatever the palette is now.
        let white = s.palette[15]
        s.feed([0x1B, 0x31, 15, 0])
        #expect(s.line(-1).palette[15] == white && s.line(0).palette[15] == RGB(0, 0, 0))

        // Not what an editor deletes at the top, what scrolls in an overlay or in part of the
        // width, or what is cleared.
        let feeds = [UInt8](repeating: 0x0A, count: 30)
        s.feed([0x01, 0x1F, 0x31, 0x1B, 0x22, 1, 0, 0, 80, 5, 0, 1] + feeds + [0x1B, 0x23])
        s.feed([0x1B, 0x25, 0, 0, 40, 24] + feeds + [0x1B, 0x25, 0, 0, 80, 24, 0x0C])
        #expect(s.historyCount == 2)

        // It outlasts the screen, until it is cleared. The numbers of lines go on.
        s.reset()
        s.feed([0x1B, 0x20, 1, 0, 0, 40, 24, 0, 2, 2])
        #expect(newest(s, 2) == "one\ntwo" && s.line(-1).cells.count == 80)
        s.clearHistory()
        #expect(s.historyCount == 0 && s.scrolledOff == 2)
    }

    @Test func historyHasALimit() {
        var s = Screen()
        for n in 1...12_000 { s.feed(Array("\(n)\r\n".utf8)) }
        #expect(s.scrolledOff == 12_000 - 23)
        #expect((9_000...Screen.historyLimit).contains(s.historyCount))
        #expect(s.text(from: (0, -1), to: (79, -1)) == "\(s.scrolledOff)")
        #expect(s.text(from: (0, -s.historyCount), to: (79, -s.historyCount)) == "\(s.scrolledOff - s.historyCount + 1)")
    }

    @Test func graphicsCodesLeaveNothing() {
        // EOU's `ed` opens a graphics window. Its text is still for reading.
        let s = screen([0x1B, 0x24, 0x1B, 0x20, 5, 0, 0, 80, 24, 0, 1, 1, 0x1B, 0x21],
                       [0x1B, 0x3A, 0xC8, 1], Array("hi".utf8), [0x1B, 0x44, 0x41, 0x41, 0x41, 0x41],
                       [0x1B, 0x52] + Array(repeating: 0x41, count: 12))
        #expect(s.text(from: (0, 0), to: (79, 23)).filter { $0 != "\n" } == "hi")
    }

    @Test func windowEndPutsBack80Columns() {
        var s = screen([0x1B, 0x20, 1, 0, 0, 40, 24, 0, 2, 2])
        #expect((s.columns, s.rows) == (40, 24))
        s.feed([0x1B, 0x24])
        #expect((s.columns, s.rows) == (80, 24))
        // Another DWSet with no DWEnd, after a program that was stopped.
        s.feed([0x1B, 0x20, 1, 0, 0, 40, 24, 0, 2, 2, 0x1B, 0x20, 2, 0, 0, 80, 24, 0, 1, 1])
        #expect(s.columns == 80)
    }

    @Test func windowsNitrOS9WouldRefuse() {
        for bad: [UInt8] in [[2, 0, 0, 81, 24], [2, 1, 0, 80, 24], [2, 0, 0, 0, 24], [9, 0, 0, 10, 10],
                             [0, 40, 0, 41, 5], [2, 0, 1, 80, 24]] {
            let s = screen(Array("x".utf8), [0x1B, 0x20] + bad + [0, 1] + (bad[0] == 0 ? [] : [1]))
            #expect(line(s, 0) == "x", "\(bad)")
        }
    }

    @Test func overlaysNest() {
        var s = screen(Array("under".utf8), [0x1B, 0x22, 1, 1, 0, 10, 3, 2, 3], Array("one".utf8),
                       [0x1B, 0x22, 1, 2, 0, 4, 2, 0, 1], Array("two".utf8))
        #expect(line(s, 0) == "uotwo")
        s.feed([0x1B, 0x23])
        #expect(line(s, 0) == "uone")
        #expect(s.cursor == (4, 0))
        s.feed([0x1B, 0x23, 0x1B, 0x23] + Array("!".utf8)) // one too many is ignored
        #expect(line(s, 0) == "under!")
        #expect(s[5, 0].foreground == 15)
    }

    @Test func workingAreaScrollsAlone() {
        let s = screen(Array("outside".utf8), [0x1B, 0x25, 10, 2, 5, 2], Array("aaaaabbbbbccc".utf8))
        #expect(line(s, 0) == "outside")
        #expect(line(s, 2) == "          bbbbb")
        #expect(line(s, 3) == "          ccc")
        #expect(s.workingArea == CellRect(x: 10, y: 2, width: 5, height: 2))
    }

    @Test func colours() {
        var s = screen([0x1B, 0x32, 4, 0x1B, 0x33, 5, 0x1F, 0x20], Array("r".utf8),
                       [0x1B, 0x31, 4, 0x24, 0x1B, 0x34, 3])
        #expect(s[0, 0].foreground == 5 && s[0, 0].background == 4)
        #expect(s.palette[4] == RGB(255, 0, 0))
        #expect(s.border == 3)
        s.feed([0x1B, 0x31, 4, 0x07, 0x1B, 0x60, 5, 1, 2, 3])
        #expect(s.palette[4] == RGB(85, 85, 85))
        #expect(s.palette[5] == RGB(1, 2, 3))
        s.feed([0x1B, 0x30])
        #expect(s.palette[4] == RGB(0xAA, 0x22, 0x22) && s.palette[5] == RGB(0xAA, 0x22, 0xAA))
    }

    /// The same numbers are the same colours as on the PicoCalc's `/term`, until a program
    /// asks for a CoCo 3 screen.
    @Test func paletteGoesWithTheScreenType() {
        let black = RGB(0, 0, 0), white = RGB(255, 255, 255), cyan = RGB(0, 255, 255)
        func window(_ type: UInt8) -> [UInt8] { [0x1B, 0x20, type, 0, 0, 40, 24, 1, 2, 2] }
        var s = screen(Array("a".utf8), [0x1B, 0x32, 0x00], Array("b".utf8),
                       [0x1B, 0x32, 0x0F], Array("c".utf8))
        #expect((0..<3).map { s.palette[Int(s[$0, 0].foreground)] } == [white, black, white])
        #expect(s.palette[Int(s[0, 0].background)] == black)

        for type: UInt8 in [1, 2, 5, 6, 7, 8] {
            s.feed(window(type))
            #expect(s.palette[0] == white && s.palette[2] == black && s.palette[15] == cyan)
        }
        s.feed(window(0xFF) + [0x1B, 0x31, 0, 0, 0x1B, 0x30]) // the same screen, so its palette
        #expect(s.palette[0] == white)
        for type: UInt8 in 0x10...0x16 {
            s.feed(window(2) + window(type) + [0x1B, 0x31, 0, 0x3F, 0x1B, 0x30])
            #expect(s.palette[0] == black && s.palette[15] == white)
        }
        s.feed(window(2) + [0x1B, 0x24]) // DWEnd
        #expect(s.palette[0] == black && s.palette[15] == white)
    }

    @Test func sizeGoesWithTheScreenType() {
        let sizes: [(types: [UInt8], columns: UInt8, rows: UInt8)] = [
            ([1], 40, 24), ([2], 80, 24), ([6, 8], 40, 25), ([5, 7], 80, 25),
            ([0x10, 0x14, 0x15, 0x16], 40, 32), ([0x11], 53, 32), ([0x12], 64, 32), ([0x13], 80, 32),
        ]
        for size in sizes {
            for type in size.types {
                func window(_ columns: UInt8, _ rows: UInt8) -> Screen {
                    screen([0x1B, 0x20, type, 0, 0, columns, rows, 1, 2, 2])
                }
                let s = window(size.columns, size.rows)
                #expect(s.columns == size.columns && s.rows == size.rows, "type \(type)")
                #expect(s.workingArea.height == size.rows, "type \(type)")
                // One too large is refused, and the screen stays as it was.
                #expect(window(size.columns + 1, size.rows).rows == 24, "type \(type)")
                #expect(window(size.columns, size.rows + 2).palette[0] == RGB(0, 0, 0), "type \(type)")
            }
        }
        // 25 rows on a text screen are taken for 24, as pico-os9 does.
        let s = screen([0x1B, 0x20, 2, 0, 0, 80, 25, 1, 2, 2])
        #expect(s.rows == 24 && s.workingArea.height == 24 && s.palette[2] == RGB(0, 0, 0))
    }

    @Test func cocoColorSet() {
        for isBlue in [false, true] {
            var s = Screen(colors: .init(.coco3, isBlue: isBlue))
            let background = isBlue ? RGB(gime: 0x09) : RGB(0, 0, 0)
            func startsRight() -> Bool {
                s.palette[Int(s[0, 0].foreground)] == RGB(255, 255, 255)
                    && s.palette[Int(s[0, 0].background)] == background
                    && s.palette[Int(s.border)] == background && s.palette[15] == RGB(0, 255, 255)
            }
            #expect(startsRight())
            s.feed([0x1B, 0x31, 0, 0x24, 0x1B, 0x30]) // DefPal
            #expect(startsRight())
            s.feed([0x1B, 0x20, 0x13, 0, 0, 80, 24, 1, 2, 2])
            #expect(s.palette[0] == RGB(0, 0, 0)) // a PicoCalc type, whatever the set
            s.feed([0x1B, 0x24]) // DWEnd
            #expect(startsRight())
        }
    }

    @Test func bellCursorAndReset() {
        var s = screen([7, 7, 5, 0x20, 0x1B, 0x2B, 1, 1])
        #expect(s.bells == 2)
        #expect(!s.cursorIsOn && s.isMidCode)
        s.reset()
        #expect(s.bells == 2 && s.cursorIsOn && !s.isMidCode)
    }

    /// Whatever comes, as from `dmem` or the wrong speed, nothing goes outside the screen.
    @Test func noiseIsSafe() {
        var random = SystemRandomNumberGenerator()
        var s = Screen()
        for _ in 0..<300_000 {
            let code: UInt8 = [0x1B, 0x1F, 0x02].randomElement(using: &random)!
            let byte = UInt8.random(in: 0...255, using: &random)
            // Mostly codes, mostly with small numbers, so that windows do get made.
            s.feed(Bool.random(using: &random) ? [code, byte & 0x3F] : [byte & 0x1F, byte])
            let at = s.cursor
            #expect(at.x < s.columns && at.y < s.rows && s.cells.count == s.columns * s.rows)
            if s.isMidCode, Int.random(in: 0..<5000, using: &random) == 0 { s.reset() }
        }
    }

    @Test func textOfASelection() {
        let s = screen(Array("one\r\ntwo three".utf8))
        #expect(s.text(from: (1, 0), to: (2, 1)) == "ne\ntwo")
        #expect(s.text(from: (2, 1), to: (1, 0)) == "ne\ntwo")
    }
}
