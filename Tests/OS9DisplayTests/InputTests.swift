import Testing
@testable import OS9Display

@Suite struct KeyMapTests {
    /// The codes are those `test_os9_keymap` in pico-os9 checks.
    @Test func keys() {
        let keys: [(Key, Modifiers, UInt8?)] = [
            (.enter, [], 0x0D), (.backspace, [], 0x08), (.tab, [], 0x09), (.forwardDelete, [], 0x7F),
            (.left, [], 0x08), (.right, [], 0x09), (.up, [], 0x0C), (.down, [], 0x0A),
            (.left, .shift, 0x18), (.right, .shift, 0x19), (.up, .shift, 0x1C), (.down, .shift, 0x1A),
            (.left, .control, 0x10), (.right, .control, 0x11), (.up, .control, 0x13), (.down, .control, 0x12),
            (.escape, [], 0x1B), (.escape, .shift, 0x05), (.escape, [.shift, .control], 0x1B),
            (.character("c"), .control, 0x03), (.character("e"), .control, 0x05),
            (.character("C"), [.control, .shift], 0x03), (.character("["), .control, 0x1B),
            (.character("@"), .control, 0x00), (.character("_"), .control, 0x1F),
            (.character("a"), [], 0x61), (.character("~"), [], 0x7E), (.character("é"), [], nil),
            (.f1, [], 0xB1), (.f2, .shift, 0xB4), (.f1, .control, 0xB5),
            (.character("S"), .alt, 0xF3), (.character("1"), .alt, 0xB1), (.up, .alt, 0x8C),
            (.character("c"), [.control, .alt], 0x83), (.escape, .alt, nil),
        ]
        for (key, modifiers, byte) in keys { #expect(KeyMap.byte(for: key, modifiers) == byte, "\(key)") }
    }
}

@Suite struct PasteTests {
    @Test func bytes() {
        #expect(PasteFeeder.bytes(of: "a\r\nb\nc\rd") == Array("a\rb\rc\rd".utf8))
        #expect(PasteFeeder.bytes(of: "a\tb") == Array("a       b".utf8))
        #expect(PasteFeeder.bytes(of: "“it’s” é €\u{1B}\u{5}") == Array("\"it's\" e ?".utf8))
        #expect(PasteFeeder("\u{1B}") == nil)
    }

    /// A program on the end of SCF's 256-byte buffer, which reads a line only now and then.
    @Test(arguments: [false, true]) func neverOverruns(upperCase: Bool) throws {
        let text = (1...300).map { i in
            i % 7 == 0 ? "" : i % 50 == 0 ? String(repeating: "long \(i) ", count: 60) : "echo line \(i)"
        }.joined(separator: "\n") + String(repeating: "\n", count: 300) + "end\n"
        var feeder = try #require(PasteFeeder(text))
        var buffer = feeder.start(), read: [UInt8] = [], turns = 0
        while !buffer.isEmpty || !feeder.isFinished {
            #expect(buffer.count <= 256)
            turns += 1
            try #require(turns < 10_000, "stuck after \(read.count) bytes")
            // The program before has its say, and only then is the next line read and echoed.
            let output = buffer.first == 0x0D ? "" : "some output\r"
            for c in Array("\(output){t1|02}/dd:".utf8) { buffer += feeder.received(c) }
            while let c = buffer.first {
                buffer.removeFirst()
                read.append(c)
                buffer += feeder.received(upperCase && c >= 0x61 ? c - 0x20 : c)
                if c == 0x0D { break }
            }
        }
        #expect(read == PasteFeeder.bytes(of: text))
    }

    @Test func waitsForTheEcho() throws {
        let first = String(repeating: "x", count: 119)
        var feeder = try #require(PasteFeeder(first + "\nsecond\nthird"))
        #expect(feeder.start() == Array((first + "\r").utf8))
        for c in "something else".utf8 { #expect(feeder.received(c).isEmpty) }
        #expect(!feeder.isFinished)
        #expect(feeder.skipEcho() == Array("second\r".utf8))
        #expect(feeder.skipEcho() == Array("third".utf8))
        #expect(feeder.isFinished && feeder.progress == 1)
    }

    /// A command's own output can have a short line's text in it.
    @Test func outputIsNotTheEcho() throws {
        var feeder = try #require(PasteFeeder("dir -e\n" + String(repeating: "-\n", count: 100)))
        #expect(feeder.start() == Array("dir -e\r".utf8))
        #expect("dir -e".utf8.allSatisfy { feeder.received($0).isEmpty })
        #expect(feeder.received(0x0D) == Array("-\r".utf8))
        for c in "------wr 0-9\r-x\r".utf8 { #expect(feeder.received(c).isEmpty) }
        #expect(feeder.received(0x2D).isEmpty)
        // A full-screen editor moves the cursor, where the shell prints a return. T/S Edit
        // draws a space first.
        #expect(feeder.received(0x20).isEmpty)
        #expect(feeder.received(0) == Array("-\r".utf8))
    }

    /// `build` reads some 127 characters at once, and prints "? " before it reads more.
    @Test(arguments: [80, 100, 127, 128, 200, 256]) func linesTheProgramReadsInParts(limit: Int) throws {
        let pattern = (0..<200).map { "\($0)." }.joined()
        let lines = Array(80...300) + [limit, 2 * limit, 600]
        let text = lines.map { pattern.prefix($0) + ($0 % 3 == 0 ? "\n\n" : "\n") }.joined() + "end\n"
        var feeder = try #require(PasteFeeder(text))
        var buffer = feeder.start(), read: [UInt8] = [], inLine = 0
        while let c = buffer.first {
            try #require(buffer.count <= 256)
            buffer.removeFirst()
            read.append(c)
            buffer += feeder.received(c)
            inLine += 1
            if c == 0x0D || inLine == limit {
                inLine = 0
                for c in "? ".utf8 { buffer += feeder.received(c) }
            }
        }
        #expect(feeder.isFinished && read == PasteFeeder.bytes(of: text))
    }

    @Test func pieces() {
        for (blanks, length) in [(0, 119), (0, 120), (2, 119), (3, 130), (119, 5), (121, 119), (400, 1000), (1, 120)] {
            for end in ["", "\n", "\n\n\n"] {
                let text = "a\n" + String(repeating: "\n", count: blanks) + String(repeating: "x", count: length) + end
                let bytes = PasteFeeder.bytes(of: text), pieces = PasteFeeder.split(bytes)
                #expect(Array(pieces.joined()) == bytes)
                #expect(pieces.allSatisfy { (1...PasteFeeder.chunkLimit).contains($0.count) })
                #expect(pieces.dropLast().allSatisfy { $0.count > 2 || $0.contains { $0 != 0x0D } })
            }
        }
    }

    @Test func blankLinesAfterMuchOutput() throws {
        var feeder = try #require(PasteFeeder("dir -e\n" + String(repeating: "\n", count: 2000) + "end\n"))
        _ = feeder.start()
        var unread = 0, turns = 0
        for c in "dir -e\r".utf8 { unread += feeder.received(c).count }
        for i in 0..<1000 { for c in "\(i) file\r".utf8 { unread += feeder.received(c).count } }
        #expect(unread == 120)
        while unread > 0 {
            #expect(unread <= 256)
            turns += 1
            try #require(turns < 5000)
            unread -= 1
            for c in "{t1|02}/dd:\r".utf8 { unread += feeder.received(c).count }
        }
        #expect(feeder.isFinished)
    }

    @Test func shortPastesGoAtOnce() throws {
        var feeder = try #require(PasteFeeder("one\ntwo\n"))
        #expect(feeder.start() == Array("one\rtwo\r".utf8))
        #expect(feeder.isFinished)
    }
}
