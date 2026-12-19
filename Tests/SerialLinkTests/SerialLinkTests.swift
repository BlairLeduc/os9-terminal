import Darwin
import Foundation
import Testing
@testable import SerialLink

@MainActor @Suite struct SerialLinkTests {
    /// What a link did, as a program using it sees it.
    @MainActor final class Log {
        var bytes: [UInt8] = []
        var states: [SerialLink.State] = []
        let link = SerialLink(retryInterval: .milliseconds(50))
        init() {
            link.onReceive = { self.bytes += $0 }
            link.onState = { self.states.append($0) }
        }
    }

    private func until(_ what: String, _ condition: () -> Bool) async throws {
        for _ in 0..<500 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("timed out: \(what)")
        throw CancellationError()
    }

    @Test func everyByteGoesBothWaysUnchanged() async throws {
        let pty = PseudoTerminal(), log = Log()
        try log.link.connect(path: pty.path, speed: 115200)
        #expect(log.states == [.connected(path: pty.path)])
        let all = Array(UInt8.min...UInt8.max) // returns, XON, XOFF and signals among them

        pty.send(all)
        try await until("received") { log.bytes.count >= all.count }
        #expect(log.bytes == all)

        log.link.send(all)
        var got: [UInt8] = []
        try await until("sent") { got += pty.receive(); return got.count >= all.count }
        #expect(got == all)
        log.link.disconnect()
        #expect(log.link.state == .disconnected)
    }

    @Test func moreThanThePortTakesAtOnceStillGoesInOrder() async throws {
        let pty = PseudoTerminal(), log = Log()
        try log.link.connect(path: pty.path, speed: 9600)
        let many = (0..<100_000).map { UInt8(truncatingIfNeeded: $0 / 7) }
        log.link.send(many)
        var got: [UInt8] = []
        try await until("sent") { got += pty.receive(); return got.count >= many.count }
        #expect(got == many)
        log.link.disconnect()
    }

    @Test func pulledOutAndPutBack() async throws {
        let name = FileManager.default.temporaryDirectory.appendingPathComponent("t1-\(UUID())").path
        defer { unlink(name) }
        let first = PseudoTerminal(), second = PseudoTerminal(), log = Log()
        symlink(first.path, name)
        try log.link.connect(path: name, speed: 115200)

        unlink(name)
        first.unplug()
        try await until("noticed") { if case .waiting = log.link.state { true } else { false } }
        log.link.send([1, 2, 3]) // goes nowhere, and does no harm
        try await Task.sleep(for: .milliseconds(200))
        #expect(log.states.count == 2)

        symlink(second.path, name)
        try await until("back") { log.link.state == .connected(path: name) }
        second.send(Array("back".utf8))
        try await until("received") { log.bytes == Array("back".utf8) }
        #expect(second.receive().isEmpty)
        log.link.disconnect()
    }

    @Test func disconnectEndsTheWait() async throws {
        let pty = PseudoTerminal(), log = Log()
        try log.link.connect(path: pty.path, speed: 115200)
        pty.unplug()
        try await until("noticed") { if case .waiting = log.link.state { true } else { false } }
        log.link.disconnect()
        try await Task.sleep(for: .milliseconds(200))
        #expect(log.states.last == .disconnected && log.states.count == 3)
    }

    /// A name that goes while the driver says nothing.
    @Test func theNameGoing() async throws {
        let name = FileManager.default.temporaryDirectory.appendingPathComponent("t1-\(UUID())").path
        let pty = PseudoTerminal(), log = Log()
        symlink(pty.path, name)
        try log.link.connect(path: name, speed: 115200)
        unlink(name)
        try await until("noticed") { if case .waiting = log.link.state { true } else { false } }
        log.link.disconnect()
    }

    @Test func speeds() throws {
        let pty = PseudoTerminal(), log = Log()
        try log.link.connect(path: pty.path, speed: 115200)
        for speed in SerialConnection.speeds { try log.link.setSpeed(speed) }
        log.link.disconnect()
    }

    @Test func oneProgramAtATime() throws {
        let pty = PseudoTerminal()
        let other = Process()
        other.executableURL = URL(fileURLWithPath: "/bin/sleep")
        other.arguments = ["30"]
        other.standardInput = FileHandle(forReadingAtPath: pty.path)
        try other.run()
        defer { other.terminate() }
        let link = SerialLink()
        let error = #expect(throws: SerialError.self) { try link.connect(path: pty.path, speed: 115200) }
        #expect(error?.description.contains("sleep (\(other.processIdentifier))") == true)
        #expect(link.state == .disconnected)
    }

    @Test func notPorts() {
        let link = SerialLink()
        #expect(throws: SerialError.self) { try link.connect(path: "/dev/cu.no-such-port", speed: 115200) }
        #expect(throws: SerialError.self) { try link.connect(path: "/dev/null", speed: 115200) }
        #expect(link.state == .disconnected)
    }
}
