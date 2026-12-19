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

        // Escape is end of file, which ends the shell. Another starts in the simulator.
        model.reset()
        view.keyDown(with: key(53, "\u{1B}"))
        try await until("another shell", seconds: 10) { atPrompt() && !model.isSilent }
        model.disconnect()
    }
}
