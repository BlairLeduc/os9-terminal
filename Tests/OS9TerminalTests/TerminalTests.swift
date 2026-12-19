import AppKit
import Darwin
import OS9Display
import SerialLink
import SwiftUI
import Testing
@testable import OS9Terminal

@MainActor private func settings() -> UserDefaults {
    let name = "OS9TerminalTests"
    let defaults = UserDefaults(suiteName: name)!
    defaults.removePersistentDomain(forName: name)
    return defaults
}

@MainActor private func until(_ what: String, seconds: Double = 5, _ condition: () -> Bool) async throws {
    for _ in 0..<Int(seconds * 100) {
        if condition() { return }
        try await Task.sleep(for: .milliseconds(10))
    }
    Issue.record("timed out: \(what)")
    throw CancellationError()
}

@MainActor private func key(_ code: UInt16, _ characters: String = "", _ plain: String? = nil,
                            _ flags: NSEvent.ModifierFlags = []) -> NSEvent {
    NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                     context: nil, characters: characters, charactersIgnoringModifiers: plain ?? characters,
                     isARepeat: false, keyCode: code)!
}

@MainActor @Suite struct TerminalTests {
    @Test func macKeys() {
        let keys: [(NSEvent, UInt8?)] = [
            (key(0, "a"), 0x61), (key(0, "A", "A", .shift), 0x41), (key(36, "\r"), 0x0D),
            (key(51, "\u{7F}"), 0x08), (key(123, "\u{F702}"), 0x08), (key(126, "\u{F700}", nil, .shift), 0x1C),
            (key(53, "\u{1B}"), 0x1B), (key(53, "\u{1B}", nil, .shift), 0x05),
            (key(8, "\u{3}", "c", .control), 0x03), (key(14, "\u{5}", "e", .control), 0x05),
            (key(1, "ß", "s", .option), 0xF3),    // a US keyboard
            (key(20, "#", "3", .option), 0x23),   // a British one
            (key(33, "", "^"), 0x5E),             // a dead key
            (key(14, "é"), nil),
        ]
        for (event, byte) in keys { #expect(TerminalView.byte(for: event) == byte, "key \(event.keyCode)") }
    }

    @Test func drawsWhatCame() throws {
        let model = TerminalModel(defaults: settings())
        let view = TerminalView(model: model)
        view.frame = NSRect(x: 0, y: 0, width: 900, height: 600)
        let image = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: image)
        let corner = try #require(image.colorAt(x: 1, y: 1)?.usingColorSpace(.sRGB))
        #expect(corner.redComponent + corner.greenComponent + corner.blueComponent < 0.1)
        model.isBlue = true
        view.cacheDisplay(in: view.bounds, to: image)
        let blue = try #require(image.colorAt(x: 1, y: 1)?.usingColorSpace(.sRGB))
        #expect(blue.blueComponent > 0.6 && blue.redComponent < 0.1)
    }

    @Test func colorSetIsKept() {
        let defaults = settings(), model = TerminalModel(defaults: defaults)
        #expect(model.colorSet == .picoCalc && model.screen.palette[0] == RGB(0, 0, 0))
        model.isBlue = true
        model.colorSet = .coco3
        #expect(model.screen.palette[0] == RGB(255, 255, 255) && model.screen.border == 1)
        let next = TerminalModel(defaults: defaults)
        #expect(next.colorSet == .coco3 && next.isBlue && next.screen.palette == model.screen.palette)
        next.colorSet = .picoCalc
        #expect(next.screen.palette[0] == RGB(0, 0, 0) && next.screen.startColors.isBlue)
    }

    @Test func keysGoToTheScreenFromTheStart() async throws {
        let host = NSHostingController(rootView: ContentView(model: TerminalModel(defaults: settings())))
        let window = NSWindow(contentViewController: host)
        window.isReleasedWhenClosed = false
        window.orderFront(nil)
        defer { window.close() }
        try await until("focus") { window.firstResponder is TerminalView }
    }

    /// A model on a pseudo-terminal, and the PicoCalc's end of it.
    private func connected(patience: TimeInterval = 5) throws -> (TerminalModel, FileHandle) {
        var far: Int32 = -1, near: Int32 = -1
        var name = [CChar](repeating: 0, count: 1024)
        try #require(openpty(&far, &near, &name, nil, nil) == 0)
        close(near)
        _ = fcntl(far, F_SETFL, O_NONBLOCK)
        let defaults = settings()
        defaults.set(String(decoding: name.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self), forKey: "port")
        let model = TerminalModel(defaults: defaults, patience: patience)
        model.connect()
        try #require(model.isConnected)
        return (model, FileHandle(fileDescriptor: far, closeOnDealloc: true))
    }

    private func read(_ far: FileHandle) -> String {
        var buffer = [UInt8](repeating: 0, count: 4096)
        let count = Darwin.read(far.fileDescriptor, &buffer, buffer.count)
        return String(decoding: buffer.prefix(max(0, count)), as: UTF8.self)
    }

    @Test func pasteWithNoEcho() async throws {
        let (model, far) = try connected(patience: 0.1)
        defer { model.disconnect() }
        let line = String(repeating: "x", count: 100), text = "\(line)1\n\(line)2\n\(line)3\n"
        var got = ""
        model.paste(text)
        try await until("stuck") { got += read(far); return model.pasteIsStuck }
        #expect(got == "\(line)1\r" && model.paste != nil)
        model.pasteWithoutEcho()
        try await until("sent") { got += read(far); return got.count == text.count }
        #expect(got == text.replacingOccurrences(of: "\n", with: "\r"))
        #expect(model.paste == nil && !model.pasteIsStuck)

        // What stops a program stops its paste, and so does disconnecting.
        for byte in [KeyMap.interrupt, KeyMap.quit] {
            model.paste(text)
            #expect(model.paste != nil)
            model.type(byte)
            #expect(model.paste == nil)
        }
        model.paste(text)
        model.disconnect()
        #expect(model.paste == nil && !model.isConnected)
    }

    @Test func selectionGoesWhenTheScreenChangesUnderIt() async throws {
        let (model, far) = try connected()
        defer { model.disconnect() }
        let view = TerminalView(model: model)
        view.frame = NSRect(x: 0, y: 0, width: 900, height: 600)
        func click(_ count: Int) -> NSEvent {
            NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 450, y: 300), modifierFlags: [], timestamp: 0,
                               windowNumber: 0, context: nil, eventNumber: 0, clickCount: count, pressure: 1)!
        }
        let copy = NSMenuItem(title: "", action: #selector(TerminalView.copy(_:)), keyEquivalent: "")
        #expect(!view.validateMenuItem(copy))
        view.mouseDown(with: click(3)) // a blank line, all 80 columns
        #expect(view.validateMenuItem(copy))

        far.write(Data("elsewhere".utf8))
        try await until("text") { model.screen[8, 0].character == "e" }
        #expect(view.validateMenuItem(copy))
        far.write(Data([0x1B, 0x20, 1, 0, 0, 40, 24, 0, 2, 2]))
        try await until("40 columns") { model.screen.columns == 40 }
        #expect(!view.validateMenuItem(copy))

        view.selectAll(nil)
        #expect(view.validateMenuItem(copy))
        far.write(Data("x".utf8))
        try await until("x") { model.screen[0, 0].character == "x" }
        #expect(!view.validateMenuItem(copy))
    }

    @Test func scrollsBack() async throws {
        let (model, far) = try connected()
        defer { model.disconnect() }
        let view = TerminalView(model: model)
        view.frame = NSRect(x: 0, y: 0, width: 900, height: 600)
        func send(_ lines: ClosedRange<Int>) async throws {
            far.write(Data(lines.map { "line \($0)\r\n" }.joined().utf8))
            try await until("line \(lines.upperBound)") {
                model.screen.text(from: (0, 22), to: (79, 22)) == "line \(lines.upperBound)"
            }
        }
        func shown() -> [String] { (view.accessibilityValue() as! String).components(separatedBy: "\n") }
        func copied() -> String? {
            NSPasteboard.general.clearContents()
            view.copy(nil)
            return NSPasteboard.general.string(forType: .string)
        }
        func wheel(_ lines: Int32) {
            let event = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: lines, wheel2: 0, wheel3: 0)!
            view.scrollWheel(with: NSEvent(cgEvent: event)!)
        }
        let kept = NSPasteboard.general.string(forType: .string)
        defer {
            NSPasteboard.general.clearContents()
            if let kept { NSPasteboard.general.setString(kept, forType: .string) }
        }

        try await send(1...100)
        #expect(shown().first == "line 78" && model.linesBack == 0)
        wheel(3)
        let back = model.linesBack
        #expect(back > 0 && shown().first == "line \(78 - back)")
        model.scroll(toLinesBack: 30)
        #expect(shown().first == "line 48" && shown().count == 24)

        // What comes meanwhile does not move it, nor lose the selection.
        let middle = NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 450, y: 300), modifierFlags: [],
                                        timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 3, pressure: 1)!
        view.mouseDown(with: middle)
        let picked = copied()
        #expect(picked.map { shown().contains($0) } == true)
        try await send(101...200)
        #expect(shown().first == "line 48" && copied() == picked)
        let scroller = try #require(view.subviews.first as? NSScroller)
        #expect(!scroller.isHidden && scroller.doubleValue < 0.5)

        // Text selected on the screen stays selected when it scrolls off.
        model.scrollToEnd()
        view.mouseDown(with: middle)
        let onScreen = copied()
        try await send(201...300)
        #expect(onScreen != nil && onScreen != picked && copied() == onScreen)

        view.selectAll(nil)
        #expect(copied()?.components(separatedBy: "\n").prefix(300) == (1...300).map { "line \($0)" }[...])

        // Both ends, and a key goes back to the screen.
        model.scrollToStart()
        model.scroll(backPages: 1)
        #expect(shown().first == "line 1")
        model.scroll(backPages: -1)
        #expect(shown().first == "line 24")
        model.type(0x20)
        #expect(model.linesBack == 0 && shown().first == "line 278" && scroller.isHidden)
        model.scrollToStart()
        model.clearHistory()
        #expect(model.linesBack == 0 && model.screen.historyCount == 0)
        try await send(301...340)
        #expect(model.linesBack == 0)
    }

    @Test func aProblemGoesWithTheStateItWasAbout() throws {
        let (model, far) = try connected()
        defer { withExtendedLifetime(far) {} }
        model.problem = "Setting 9600 baud: no"
        model.disconnect()
        #expect(model.problem == nil)
        model.port = "/dev/cu.no-such-port"
        model.connect()
        #expect(model.problem != nil)
    }

    /// Against the simulated PicoCalc, when there is one: `tools/test.sh --sim` runs it.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["OS9_SIM"] != nil), .timeLimit(.minutes(3)))
    func realShell() async throws {
        let defaults = settings()
        defaults.set(ProcessInfo.processInfo.environment["OS9_SIM"], forKey: "port")
        let model = TerminalModel(defaults: defaults), view = TerminalView(model: model)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600), styleMask: .titled,
                              backing: .buffered, defer: false)
        window.contentView = view
        func type(_ text: String) {
            for c in text { view.keyDown(with: c == "\n" ? key(36, "\r") : key(0, String(c))) }
        }
        func lines() -> [String] {
            model.screen.text(from: (0, 0), to: (model.screen.columns - 1, model.screen.rows - 1))
                .components(separatedBy: "\n")
        }
        func picture(_ name: String) throws {
            guard let folder = ProcessInfo.processInfo.environment["OS9_PICTURES"] else { return }
            let image = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: image)
            try image.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(folder)/\(name).png"))
        }
        let prompt = /\{.*\}\/.*:$/
        func atPrompt() -> Bool { lines()[model.screen.cursor.y].contains(prompt) }

        model.connect()
        #expect(model.problem == nil)
        // SCF holds what is typed until the shell is there to read it.
        type("\n")
        try await until("prompt", seconds: 10, atPrompt)

        // Rubbing out, both ways.
        type("echo helpx")
        view.keyDown(with: key(51, "\u{7F}"))
        view.keyDown(with: key(123, "\u{F702}"))
        type("lo there\n")
        try await until("echo") { lines().contains("hello there") && atPrompt() }

        // A full-screen program: it shows the sector, and Q and Y leave it.
        type("ded startup\n")
        try await until("ded") { lines().last?.hasPrefix("CMD:") == true || lines()[22].hasPrefix("CMD:") }
        #expect(lines()[0].contains("LSN=$"))
        #expect(model.screen.cells.contains { $0.background != model.screen.startColors.background })
        try picture("ded")
        type("q")
        try await until("sure?") { lines().joined().contains("Are you sure?") }
        type("y")
        try await until("left ded", atPrompt)

        // Ctrl+E stops a program. The shell then reads the character too, and shows a dot.
        type("sleep 0\n")
        try await Task.sleep(for: .milliseconds(500))
        #expect(!atPrompt())
        view.keyDown(with: key(14, "\u{5}", "e", .control))
        try await until("quit") { lines().contains("Error #002") && lines()[model.screen.cursor.y].hasSuffix(":.") }
        type("\n")
        try await until("prompt", atPrompt)

        // The up arrow shows the line before, and Ctrl+A takes it.
        model.reset()
        type("echo again\n")
        try await until("again") { lines().contains("again") && atPrompt() }
        view.keyDown(with: key(126, "\u{F700}"))
        try await until("history") { lines()[model.screen.cursor.y].hasSuffix(":echo again") }
        view.keyDown(with: key(0, "\u{1}", "a", .control))
        type("\n")
        try await until("again, again") { lines().filter { $0 == "again" }.count == 2 && atPrompt() }

        // 150 lines, some 6 KB, into a file, with a command in front that reads nothing
        // for a second. Then back out of it, to see that each line is there.
        model.reset()
        let file = (1...150).map { "line \($0) of the paste, 0123456789 abcdefghij" }
        model.paste(["sleep 60", "build /r0/pasted"].joined(separator: "\n") + "\n" + file.joined(separator: "\n") + "\n\n")
        #expect(model.paste != nil)
        try await until("paste", seconds: 60) { model.paste == nil }
        try await until("build finished", atPrompt)
        try picture("paste")
        model.reset()
        type("dir -e /r0\n")
        try await until("dir") { lines().contains { $0.hasSuffix("pasted") } && atPrompt() }
        let size = String(file.map { $0.count + 1 }.reduce(0, +), radix: 16, uppercase: true)
        let entry = lines().first { $0.hasSuffix("pasted") }
        #expect(entry?.split(separator: " ").contains { $0 == size } == true, "\(size) not in \(entry ?? "")")
        model.reset()
        type("list /r0/pasted\n")
        try await until("list", seconds: 10) { lines().contains(file[149]) && atPrompt() }
        #expect(lines().filter { !$0.isEmpty }.dropLast().suffix(20) == file.suffix(20)[...])

        // Short lines that are also in what the command in front prints, and many blank ones.
        // tools/test.sh fails if the simulator lost a byte.
        for many in [String(repeating: "-\n", count: 250), String(repeating: "\n", count: 600)] {
            model.reset()
            model.paste("dir -e /dd/cmds\n" + many + "echo all of it\n")
            try await until("short lines", seconds: 60) { model.paste == nil }
            try await until("the last line", seconds: 10) { lines().contains("all of it") && atPrompt() }
        }

        // Lines longer than the 128 characters `build` reads at once, which it prompts in the
        // middle of. (One of just 128 ends it, since a blank line is left.)
        model.reset()
        model.clearHistory()
        let long = [90, 126, 127, 129, 140, 250, 255, 257, 400, 700].map { n in
            String((0..<200).map { "\(n)-\($0)." }.joined().prefix(n))
        }
        model.paste("build /r0/long\n" + long.joined(separator: "\n") + "\n\n")
        try await until("long lines", seconds: 30) { model.paste == nil }
        try await until("build finished", atPrompt)
        model.reset()
        type("list /r0/long\n")
        try await until("list", seconds: 10) { model.screen.historyCount > 0 && atPrompt() }
        let listed = model.screen.text(from: (0, -model.screen.historyCount), to: (79, 23))
            .filter { $0 != "\n" }
        #expect(listed.contains(long.joined()))

        // Escape is end of file, which ends the shell. Another starts in the simulator.
        model.reset()
        view.keyDown(with: key(53, "\u{1B}"))
        try await until("another shell", seconds: 10) { atPrompt() && !model.isSilent }
        model.disconnect()
    }
}
