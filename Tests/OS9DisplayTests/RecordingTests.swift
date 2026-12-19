import Foundation
import Testing
@testable import OS9Display

/// What NitrOS-9 3.3.0 itself left on the screen, recorded in XRoar by pico-os9's
/// `tools/record-gfx.py`. Each recording is a list of writes to a window and, after some of
/// them, the 80x24 or 40x24 characters and attributes the CoCo 3's video chip had.
@Suite struct RecordingTests {
    @Test(arguments: ["ttext", "tinsdel", "tctrl", "toverlay", "tblink", "chars"], [40, 80])
    func sameScreenAsNitrOS9(name: String, columns: Int) throws {
        for size in [1, 7, 100_000] { try replay("\(name)\(columns)", readsOf: size) }
    }

    /// Text and drawing codes mixed, in text windows: NitrOS-9 refuses the drawing.
    @Test(arguments: ["textdraw", "tblink"])
    func textWithOtherCodes(name: String) throws {
        for size in [1, 7, 100_000] { try replay(name, readsOf: size) }
    }

    private func replay(_ name: String, readsOf size: Int) throws {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: "gfx",
                                                 subdirectory: "Recordings"))
        let file = [UInt8](try Data(contentsOf: url))
        #expect(file.prefix(4) == [0x50, 0x47, 0x46, 0x58][...])
        func word(_ i: Int) -> Int { Int(file[i]) << 8 | Int(file[i + 1]) }

        var screen = Screen()
        var i = 5, dumps = 0
        while i + 3 <= file.count {
            let op = file[i], length = word(i + 1)
            let payload = file[(i + 3)..<(i + 3 + length)]
            i += 3 + length
            if op == 7 { continue } // use a window: these have one
            i += 1                  // the error
            switch op {
            case 1:
                var rest = payload
                while !rest.isEmpty {
                    screen.feed(rest.prefix(size))
                    rest = rest.dropFirst(size)
                }
            case 2: i += 6          // a GetStat's answer
            case 4:
                let packed = word(i)
                let want = unpack(file[(i + 2)..<(i + 2 + packed)])
                i += 2 + packed
                dumps += 1
                let got = memory(of: screen)
                try #require(want.count == got.count)
                let first = want.indices.first { want[$0] != got[$0] }
                #expect(first == nil, "\(name), reads of \(size), screen \(dumps): first difference at column \((first ?? 0) / 2 % screen.columns), row \((first ?? 0) / 2 / screen.columns)")
            default: Issue.record("\(name): operation \(op)")
            }
        }
        #expect(dumps > 0)
    }

    private func unpack(_ packed: ArraySlice<UInt8>) -> [UInt8] {
        var out: [UInt8] = [], i = packed.startIndex
        while i < packed.endIndex {
            let header = Int(packed[i])
            i += 1
            if header >= 128 {
                out += Array(repeating: packed[i], count: header - 126)
                i += 1
            } else {
                out += packed[i...(i + header)]
                i += header + 1
            }
        }
        // The chip looks at 7 bits of a character.
        return out.enumerated().map { $0.offset % 2 == 0 ? $0.element & 0x7F : $0.element }
    }

    /// The screen as a CoCo 3's memory has it, the cursor included.
    private func memory(of screen: Screen) -> [UInt8] {
        screen.cells.enumerated().flatMap { i, cell -> [UInt8] in
            let code: UInt8 = switch cell.code {
            case 0x5E: 0x60
            case 0x5F: 0x7F
            case 0x60: 0x27
            default: cell.code
            }
            var (fore, back) = (cell.foreground & 7, cell.background & 7)
            if screen.cursorIsOn, i == screen.cursor.y * screen.columns + screen.cursor.x { swap(&fore, &back) }
            return [code, (cell.blink ? 0x80 : 0) | (cell.underline ? 0x40 : 0) | fore << 3 | back]
        }
    }
}
