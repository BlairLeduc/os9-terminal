import Darwin
import Foundation

/// A pretend serial port: the test has the PicoCalc's end.
final class PseudoTerminal: @unchecked Sendable {
    let path: String
    private var far: Int32 = -1

    init() {
        var near: Int32 = -1
        var name = [CChar](repeating: 0, count: 1024)
        precondition(openpty(&far, &near, &name, nil, nil) == 0)
        path = String(decoding: name.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
        Darwin.close(near)
        _ = fcntl(far, F_SETFL, O_NONBLOCK)
        _ = fcntl(far, F_SETFD, FD_CLOEXEC)
    }
    deinit { unplug() }

    func send(_ bytes: [UInt8]) { _ = Darwin.write(far, bytes, bytes.count) }

    func receive() -> [UInt8] {
        var buffer = [UInt8](repeating: 0, count: 65536)
        let count = read(far, &buffer, buffer.count)
        return count > 0 ? Array(buffer[0..<count]) : []
    }

    /// Whether a program has the Mac's end open. Only once one has, and with nothing unread.
    var isInUse: Bool {
        var byte: UInt8 = 0
        return read(far, &byte, 1) != 0
    }

    func unplug() {
        if far >= 0 { Darwin.close(far) }
        far = -1
    }
}
