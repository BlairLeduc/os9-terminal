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
        #expect(s[5, 0].foreground == 0)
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
        #expect(s.palette[4] == RGB(255, 0, 0) && s.palette[0] == RGB(255, 255, 255))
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
