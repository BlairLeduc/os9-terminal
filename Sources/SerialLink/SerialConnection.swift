import Darwin
import Foundation

public struct SerialError: Error, Equatable, CustomStringConvertible, LocalizedError {
    public let description: String
    public var errorDescription: String? { description }
    init(_ description: String) { self.description = description }
    init(_ what: String, _ number: Int32) { self.init("\(what): \(String(cString: strerror(number)))") }
}

/// One open serial port, raw, 8-N-1, with no flow control: `/t1` has none
/// (`serial_t1.c`). A thread of its own does all the reading and writing, so nothing here
/// waits for the port.
public final class SerialConnection: @unchecked Sendable {
    public enum Event: Sendable {
        case received([UInt8])
        /// The last event. There is a reason unless `close` was called.
        case closed(reason: String?)
    }

    /// What `/t1` can be set to (pico-os9's `os9_scf_baud_hz`).
    public static let speeds = [300, 600, 1200, 2400, 4800, 9600, 19200, 38400, 57600, 115200]

    public let path: String
    private let fd: Int32
    private let device: dev_t?
    private let wake: (read: Int32, write: Int32)
    private let onEvent: @Sendable (Event) -> Void

    private let lock = NSLock() // for these two
    private var pending: [UInt8] = []
    private var isClosing = false
    private let running = DispatchGroup() // left when the port is closed

    /// Opens the port for this program alone. Events come on another thread.
    public init(path: String, speed: Int, onEvent: @escaping @Sendable (Event) -> Void) throws {
        let fd = open(path, O_RDWR | O_NOCTTY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else {
            throw errno == EBUSY ? SerialError("\(path) is in use by another program") : SerialError(path, errno)
        }
        do {
            guard isatty(fd) == 1 else { throw SerialError("\(path) is not a serial port") }
            // From here on, another program's open fails with EBUSY.
            guard ioctl(fd, 0x2000_740D /* TIOCEXCL */) == 0 else { throw SerialError(path, errno) }
            try Self.configure(fd, speed: speed)
            tcflush(fd, TCIOFLUSH)
            var ends: [Int32] = [0, 0]
            guard pipe(&ends) == 0 else { throw SerialError("pipe", errno) }
            for end in ends {
                _ = fcntl(end, F_SETFL, O_NONBLOCK)
                _ = fcntl(end, F_SETFD, FD_CLOEXEC)
            }
            wake = (ends[0], ends[1])
        } catch {
            Darwin.close(fd)
            throw error
        }
        self.path = path
        self.fd = fd
        device = Self.device(at: path)
        self.onEvent = onEvent
        running.enter()
        Thread { self.run() }.start()
    }

    public func write(_ bytes: [UInt8]) {
        lock.withLock { pending += bytes }
        poke()
    }

    /// Bytes given to `write` that the port has not taken are lost. The port is closed on
    /// return, and so can be opened again, unless its driver takes longer than anyone should
    /// wait for.
    public func close() {
        lock.withLock { isClosing = true }
        poke()
        _ = running.wait(timeout: .now() + 0.5)
    }

    public func setSpeed(_ speed: Int) throws {
        try lock.withLock {
            guard !isClosing else { return }
            try Self.configure(fd, speed: speed)
        }
    }

    private static func configure(_ fd: Int32, speed: Int) throws {
        var t = termios()
        guard tcgetattr(fd, &t) == 0 else { throw SerialError("Reading the port's settings", errno) }
        cfmakeraw(&t)
        t.c_cflag &= ~tcflag_t(CSIZE | PARENB | CSTOPB | CRTSCTS | HUPCL)
        t.c_cflag |= tcflag_t(CS8 | CREAD | CLOCAL)
        t.c_iflag &= ~tcflag_t(IXON | IXOFF | IXANY)
        guard cfsetspeed(&t, speed_t(speed)) == 0, tcsetattr(fd, TCSANOW, &t) == 0 else {
            throw SerialError("Setting \(speed) baud", errno)
        }
    }

    private func poke() {
        var byte: UInt8 = 0
        lock.withLock { if !hasEnded { _ = Darwin.write(wake.write, &byte, 1) } }
    }

    // MARK: The thread

    private var hasEnded = false // under the lock as well

    private func run() {
        let reason = loop()
        lock.withLock {
            isClosing = true
            hasEnded = true
            tcflush(fd, TCIOFLUSH) // or close waits for a device that is not there
            Darwin.close(fd)
            Darwin.close(wake.read)
            Darwin.close(wake.write)
        }
        running.leave()
        onEvent(.closed(reason: reason))
    }

    /// Until the port goes, with the reason, or `close`, with none.
    private func loop() -> String? {
        var buffer = [UInt8](repeating: 0, count: 4096)
        let clock = ContinuousClock()
        var nextLook = clock.now + .seconds(1)
        while true {
            let (closing, waiting) = lock.withLock { (isClosing, !pending.isEmpty) }
            if closing { return nil }

            var readable = FDSet(fd, wake.read), writable = waiting ? FDSet(fd) : FDSet()
            var timeout = timeval(tv_sec: 1, tv_usec: 0)
            let ready = select(max(fd, wake.read) + 1, &readable.set, &writable.set, nil, &timeout)
            if ready < 0, errno != EINTR { return String(cString: strerror(errno)) }
            // A driver may say nothing when its device is pulled out, but the name goes.
            if clock.now >= nextLook {
                if Self.device(at: path) != device { return "The port has gone" }
                nextLook = clock.now + .seconds(1)
            }
            if ready <= 0 { continue }

            if readable.has(wake.read) { while read(wake.read, &buffer, buffer.count) > 0 {} }
            if readable.has(fd) {
                let count = read(fd, &buffer, buffer.count)
                if count > 0 {
                    onEvent(.received(Array(buffer[0..<count])))
                } else if count == 0 {
                    return "The port has gone"
                } else if errno != EAGAIN, errno != EINTR {
                    return Self.describe(errno)
                }
            }
            if writable.has(fd) {
                let failure: Int32 = lock.withLock {
                    let count = Darwin.write(fd, pending, pending.count)
                    if count > 0 { pending.removeFirst(count) }
                    return count < 0 ? errno : 0
                }
                if failure != 0, failure != EAGAIN, failure != EINTR { return Self.describe(failure) }
            }
        }
    }

    private static func describe(_ number: Int32) -> String {
        number == ENXIO || number == EIO ? "The port has gone" : String(cString: strerror(number))
    }

    private static func device(at path: String) -> dev_t? {
        var info = stat()
        return stat(path, &info) == 0 ? info.st_rdev : nil
    }
}

/// `select`'s set of descriptors. (macOS's `poll` is not to be trusted with serial ports.)
private struct FDSet {
    var set = fd_set()
    init(_ fds: Int32...) {
        for fd in fds {
            precondition(fd < 1024)
            withUnsafeMutableBytes(of: &set) { $0.bindMemory(to: UInt32.self)[Int(fd / 32)] |= 1 << UInt32(fd % 32) }
        }
    }
    func has(_ fd: Int32) -> Bool {
        withUnsafeBytes(of: set) { $0.bindMemory(to: UInt32.self)[Int(fd / 32)] & 1 << UInt32(fd % 32) != 0 }
    }
}
