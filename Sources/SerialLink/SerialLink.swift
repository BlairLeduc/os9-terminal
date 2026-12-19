import Foundation

/// A port that is kept connected: when it goes, because the cable was pulled, this waits
/// for the same one and opens it again, until told to disconnect.
@MainActor public final class SerialLink {
    public enum State: Equatable, Sendable {
        case disconnected
        case connected(path: String)
        case waiting(path: String, reason: String)
    }

    public private(set) var state = State.disconnected {
        didSet { if state != oldValue { onState(state) } }
    }
    public var onState: (State) -> Void = { _ in }
    public var onReceive: ([UInt8]) -> Void = { _ in }

    private var connection: SerialConnection?
    private var speed = 115200
    private var session = 0 // events from a connection before this one do not count
    private var retry: Task<Void, Never>?
    private let retryInterval: Duration

    public init(retryInterval: Duration = .seconds(1)) { self.retryInterval = retryInterval }
    deinit {
        retry?.cancel()
        connection?.close() // its thread keeps it alive otherwise
    }

    public func connect(path: String, speed: Int) throws {
        disconnect()
        self.speed = speed
        try open(path)
    }

    public func disconnect() {
        session += 1
        retry?.cancel()
        retry = nil
        connection?.close()
        connection = nil
        state = .disconnected
    }

    /// For the port as it is, and for when it comes back.
    public func setSpeed(_ speed: Int) throws {
        self.speed = speed
        try connection?.setSpeed(speed)
    }

    public func send(_ bytes: [UInt8]) { connection?.write(bytes) }

    private func open(_ path: String) throws {
        let users = SerialPort.users(of: path)
        guard users.isEmpty else {
            throw SerialError("\(path) is in use by \(users.joined(separator: ", ")). Only one program can read it at a time.")
        }
        session += 1
        let session = session
        connection = try SerialConnection(path: path, speed: speed) { [weak self] event in
            // The main queue, and not a task each, to keep them in order.
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.handle(event, session, path) } }
        }
        state = .connected(path: path)
    }

    private func handle(_ event: SerialConnection.Event, _ session: Int, _ path: String) {
        guard session == self.session else { return }
        switch event {
        case .received(let bytes): onReceive(bytes)
        case .closed(let reason):
            connection = nil
            state = .waiting(path: path, reason: reason ?? "Closed")
            retry = Task { [weak self, retryInterval] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: retryInterval)
                    guard let self, !Task.isCancelled, case .waiting = self.state else { return }
                    if FileManager.default.fileExists(atPath: path), (try? self.open(path)) != nil { return }
                }
            }
        }
    }
}
