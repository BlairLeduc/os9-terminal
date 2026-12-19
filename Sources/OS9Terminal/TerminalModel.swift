import AppKit
import OS9Display
import SerialLink

/// The terminal: a serial link, the screen it draws on, and a paste on its way.
@MainActor final class TerminalModel: ObservableObject {
    @Published private(set) var ports: [SerialPort] = []
    @Published private(set) var state = SerialLink.State.disconnected
    /// The paste being sent, if there is one.
    @Published private(set) var paste: PasteFeeder?
    @Published private(set) var pasteIsStuck = false
    @Published var problem: String?
    /// Nothing has come since connecting.
    @Published private(set) var isSilent = true

    /// The Other Device window's. They are not `@State` in the view because that is a macro
    /// from the macOS 27 SDK on, and only Xcode has the plugin for it.
    @Published var isAskingForPath = false
    @Published var typedPath = ""

    @Published var port: String { didSet { defaults.set(port, forKey: "port") } }
    @Published var speed: Int {
        didSet {
            defaults.set(speed, forKey: "speed")
            do { try link.setSpeed(speed) } catch { problem = error.localizedDescription }
        }
    }
    @Published var connectsAtLaunch: Bool { didSet { defaults.set(connectsAtLaunch, forKey: "connectAtLaunch") } }
    @Published var isBlue: Bool {
        didSet {
            defaults.set(isBlue, forKey: "whiteOnBlue")
            recolor()
        }
    }
    @Published var colorSet: Screen.ColorSet {
        didSet {
            defaults.set(colorSet.rawValue, forKey: "colorSet")
            recolor()
        }
    }

    private(set) var screen: Screen
    /// For the view, after the screen has changed.
    var onScreenChange: () -> Void = {}

    private let link: SerialLink
    private let defaults: UserDefaults
    private var portWatch: Timer?
    private var pasteWatch: Timer?
    private var lastEcho = Date()
    private var pasteIgnoresEcho = false
    /// How long with no echo until the paste asks what to do.
    private let patience: TimeInterval

    init(defaults: UserDefaults = .standard, link: SerialLink = SerialLink(), patience: TimeInterval = 5) {
        self.defaults = defaults
        self.link = link
        self.patience = patience
        port = defaults.string(forKey: "port") ?? ""
        speed = defaults.object(forKey: "speed") == nil ? 115200 : defaults.integer(forKey: "speed")
        connectsAtLaunch = defaults.bool(forKey: "connectAtLaunch")
        let colors = Screen.Colors(defaults.string(forKey: "colorSet").flatMap(Screen.ColorSet.init) ?? .picoCalc,
                                   isBlue: defaults.bool(forKey: "whiteOnBlue"))
        (isBlue, colorSet) = (colors.isBlue, colors.colorSet)
        screen = Screen(colors: colors)
        if !SerialConnection.speeds.contains(speed) { speed = 115200 }

        link.onState = { [weak self] in self?.stateChanged($0) }
        link.onReceive = { [weak self] in self?.received($0) }
        refreshPorts()
        portWatch = .scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshPorts() }
        }
    }

    // MARK: Connecting

    var isConnected: Bool { if case .connected = state { true } else { false } }

    private func refreshPorts() {
        let now = SerialPort.all()
        if now != ports { ports = now }
        if port.isEmpty, let likely = now.first(where: \.mayBePicoCalc) { port = likely.path }
    }

    func connect() {
        problem = nil
        do {
            try link.connect(path: port, speed: speed)
            reset()
            isSilent = true
        } catch {
            problem = error.localizedDescription
        }
    }

    func disconnect() { link.disconnect() }

    private func stateChanged(_ new: SerialLink.State) {
        state = new
        problem = nil // it was about the state before
        screen.dropHalfCode()
        if !isConnected { cancelPaste() }
        onScreenChange()
    }

    /// The screen is cleared, since what is on it was drawn with the other numbers.
    private func recolor() {
        screen.startColors = Screen.Colors(colorSet, isBlue: isBlue)
        reset()
    }

    func reset() {
        screen.reset()
        scrollToEnd()
    }

    // MARK: The history

    /// The number (`Screen.scrolledOff`) of the line at the top of the view, when that is
    /// not the screen's. It stays there while more comes.
    private var topLine: Int?

    /// How many lines up from the screen the view is.
    var linesBack: Int { topLine.map { min(max(0, screen.scrolledOff - $0), screen.historyCount) } ?? 0 }

    func scroll(toLinesBack lines: Int) {
        let lines = min(max(0, lines), screen.historyCount)
        topLine = lines == 0 ? nil : screen.scrolledOff - lines
        onScreenChange()
    }
    func scroll(back lines: Int) { scroll(toLinesBack: linesBack + lines) }
    /// A page, less a line to find the place by.
    func scroll(backPages pages: Int) { scroll(back: pages * (screen.rows - 1)) }
    func scrollToStart() { scroll(toLinesBack: screen.historyCount) }
    func scrollToEnd() { scroll(toLinesBack: 0) }

    func clearHistory() {
        screen.clearHistory()
        scrollToEnd()
    }

    private func received(_ bytes: [UInt8]) {
        let bells = screen.bells
        var next: [UInt8] = [], feeder = paste
        // One piece at most: what is left of `bytes` came before it was sent, and so has no
        // echo of it.
        screen.feed(bytes) { if next.isEmpty { next = feeder?.received($0) ?? [] } }
        if feeder != nil { paste = feeder }
        if screen.bells != bells { NSSound.beep() }
        if isSilent { isSilent = false }
        if !next.isEmpty { pasted(next) }
        onScreenChange()
    }

    // MARK: Sending

    func type(_ byte: UInt8) {
        guard isConnected else { return NSSound.beep() }
        // A signal is meant for what the paste goes to as well.
        if byte == KeyMap.interrupt || byte == KeyMap.quit { cancelPaste() }
        if linesBack > 0 { scrollToEnd() }
        link.send([byte])
    }

    func paste(_ text: String) {
        guard isConnected, paste == nil, var feeder = PasteFeeder(text) else { return NSSound.beep() }
        if linesBack > 0 { scrollToEnd() }
        let first = feeder.start()
        paste = feeder
        pasteIgnoresEcho = false
        pasteWatch = .scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.watchPaste() }
        }
        pasted(first)
    }

    private func pasted(_ bytes: [UInt8]) {
        link.send(bytes)
        lastEcho = Date()
        pasteIsStuck = false
        if paste?.isFinished == true { cancelPaste() }
    }

    private func watchPaste() {
        if pasteIgnoresEcho, let next = paste?.skipEcho() {
            pasted(next)
        } else {
            pasteIsStuck = Date().timeIntervalSince(lastEcho) > patience
        }
    }

    /// Give up on the echo, and send a piece each second.
    func pasteWithoutEcho() {
        pasteIgnoresEcho = true
        watchPaste()
    }

    func cancelPaste() {
        pasteWatch?.invalidate()
        pasteWatch = nil
        paste = nil
        pasteIsStuck = false
    }
}
