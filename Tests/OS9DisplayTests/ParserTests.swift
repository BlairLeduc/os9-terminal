import Testing
@testable import OS9Display

@Suite struct ParserTests {
    private func parse(_ bytes: [UInt8]) -> [DisplayCode] {
        var parser = CodeParser()
        return bytes.compactMap { parser.next($0) }
    }

    /// Every code there is, and a letter after it. The parameters are themselves codes and
    /// letters, so a wrong length shows. Lengths from pico-os9's docs/design.md §8 #9.
    @Test func everyCodeIsTakenWhole() {
        let lengths: [UInt8: Int] = [
            0x21: 0, 0x22: 7, 0x23: 0, 0x24: 0, 0x25: 4, 0x29: 4, 0x2A: 2, 0x2C: 10, 0x2D: 6,
            0x2E: 2, 0x2F: 1, 0x30: 0, 0x31: 2, 0x32: 1, 0x33: 1, 0x34: 1, 0x35: 1, 0x36: 1,
            0x39: 2, 0x3A: 2, 0x3C: 1, 0x3D: 1, 0x3F: 1, 0x40: 4, 0x41: 4, 0x42: 4, 0x43: 4,
            0x44: 4, 0x45: 4, 0x46: 4, 0x47: 4, 0x48: 4, 0x49: 4, 0x4A: 4, 0x4B: 4, 0x4E: 4,
            0x4F: 0, 0x50: 2, 0x51: 4, 0x52: 12, 0x53: 2, 0x54: 4,
            0x60: 4, 0x61: 2, 0x62: 2, 0x63: 2,
        ]
        let filler: [UInt8] = [0x1B, 0x41, 0x02, 0x1F, 0x20, 0x0C, 0x1B, 0x05, 0x30, 0x1B, 0x0A, 0x41]
        for code in UInt8.min...UInt8.max where code != 0x20 && code != 0x2B {
            let parameters = Array(filler.prefix(lengths[code] ?? 0))
            let expected: [DisplayCode] = lengths[code] == nil ? [] : [.escape(code, parameters)]
            #expect(parse([0x1B, code] + parameters + [0x5A]) == expected + [.character(0x5A)],
                    "$1B code \(code)")
        }
    }

    @Test func windowTypeSetsTheLengthOfDWSet() {
        #expect(parse([0x1B, 0x20, 2, 0, 0, 80, 24, 0, 1, 1, 0x41]) ==
                [.escape(0x20, [2, 0, 0, 80, 24, 0, 1, 1]), .character(0x41)])
        for type: UInt8 in [0x00, 0xFF] {
            #expect(parse([0x1B, 0x20, type, 0, 0, 80, 24, 0, 1, 0x41]) ==
                    [.escape(0x20, [type, 0, 0, 80, 24, 0, 1]), .character(0x41)])
        }
    }

    @Test func bufferDataIsPassedOver() {
        for length in [0, 1, 300] {
            let header: [UInt8] = [1, 1, 5, 0, 8, 0, 8, UInt8(length >> 8), UInt8(length & 255)]
            let data = (0..<length).map { _ in UInt8(0x1B) }
            #expect(parse([0x1B, 0x2B] + header + data + [0x41]) ==
                    [.escape(0x2B, header), .character(0x41)])
        }
    }

    @Test func shortCodes() {
        #expect(parse([0x02, 0x1B, 0x0C, 0x05, 0x20, 0x1F, 0x22, 0x07]) ==
                [.cursorXY(0x1B, 0x0C), .cursorSwitch(0x20), .attribute(0x22), .control(0x07)])
        var parser = CodeParser()
        _ = parser.next(0x1B)
        #expect(parser.isMidCode)
    }
}
