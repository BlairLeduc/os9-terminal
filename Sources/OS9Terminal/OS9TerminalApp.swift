import OS9Display
import SerialLink
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular) // for `swift run`, which has no bundle
        NSApp.activate()
        NotificationCenter.default.addObserver(self, selector: #selector(windowWillClose),
                                               name: NSWindow.willCloseNotification, object: nil)
    }
    /// Closing the terminal quits with Help still open too: nothing would bring it back.
    @objc private func windowWillClose(_ notification: Notification) {
        guard (notification.object as? NSWindow)?.identifier?.rawValue == OS9TerminalApp.terminal else { return }
        DispatchQueue.main.async { NSApp.terminate(nil) }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { true }
}

@main struct OS9TerminalApp: App {
    static let terminal = "terminal"
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @StateObject private var model = TerminalModel()

    var body: some Scene {
        Window("OS-9 Terminal", id: Self.terminal) {
            ContentView(model: model)
                .onAppear { if model.connectsAtLaunch, !model.port.isEmpty { model.connect() } }
        }
        .defaultSize(width: 900, height: 620)
        .commands {
            CommandMenu("Connection") {
                ConnectButton(model: model).keyboardShortcut("d")
                Toggle("Connect When Opened", isOn: $model.connectsAtLaunch)
                Divider()
                Button("Reset Screen") { model.reset() }.keyboardShortcut("r")
            }
            CommandGroup(before: .toolbar) {
                Button("Scroll Page Up") { model.scroll(backPages: 1) }.keyboardShortcut(.pageUp)
                Button("Scroll Page Down") { model.scroll(backPages: -1) }.keyboardShortcut(.pageDown)
                Button("Scroll to Start of History") { model.scrollToStart() }.keyboardShortcut(.home)
                Button("Scroll to End") { model.scrollToEnd() }.keyboardShortcut(.end)
                Button("Clear History") { model.clearHistory() }
                Divider()
                Picker("Colour Set (Resets Screen)", selection: $model.colorSet) {
                    Text("PicoCalc /term").tag(Screen.ColorSet.picoCalc)
                    Text("CoCo 3").tag(Screen.ColorSet.coco3)
                }
                Picker("Starting Colours (Resets Screen)", selection: $model.isBlue) {
                    Text("White on Black").tag(false)
                    Text("White on Blue").tag(true)
                }
            }
            CommandGroup(replacing: .help) { HelpButton() }
        }

        Window("OS-9 Terminal Help", id: HelpButton.window) { HelpView() }
            .defaultSize(width: 640, height: 700)
            .commandsRemoved() // or the Window menu has it too
    }
}

struct ConnectButton: View {
    @ObservedObject var model: TerminalModel
    var body: some View {
        if model.state == .disconnected {
            Button("Connect") { model.connect() }.disabled(model.port.isEmpty)
        } else {
            Button("Disconnect") { model.disconnect() }
        }
    }
}

struct ContentView: View {
    @ObservedObject var model: TerminalModel

    var body: some View {
        VStack(spacing: 0) {
            TerminalScreen(model: model)
                .frame(minWidth: 480, minHeight: 320)
                .overlay { if model.state == .disconnected { hint } }
            statusBar
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                portPicker
                Picker("Speed", selection: $model.speed) {
                    ForEach(SerialConnection.speeds.reversed(), id: \.self) { Text(verbatim: "\($0)").tag($0) }
                }
                .help("Speed in baud. /t1 starts at 115200.")
                ConnectButton(model: model)
            }
        }
        .alert("Other Device", isPresented: $model.isAskingForPath) {
            TextField("/dev/cu.…", text: $model.typedPath)
            Button("Choose") { if !model.typedPath.isEmpty { model.port = model.typedPath } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The path of a serial device or a pseudo-terminal.")
        }
    }

    private var portPicker: some View {
        Menu {
            Picker("Port", selection: $model.port) {
                ForEach(model.ports) { port in
                    Text(verbatim: port.product.map { "\(port.name) (\($0))" } ?? port.name).tag(port.path)
                }
                if !model.port.isEmpty, !model.ports.contains(where: { $0.path == model.port }) {
                    Text(verbatim: "\(model.port) (not here)").tag(model.port)
                }
            }
            .pickerStyle(.inline)
            Divider()
            Button("Other Device…") {
                model.typedPath = model.port
                model.isAskingForPath = true
            }
        } label: {
            Text(verbatim: model.port.isEmpty ? "Choose a Port"
                 : (model.port as NSString).lastPathComponent.replacingOccurrences(of: "cu.", with: ""))
        }
        .disabled(model.state != .disconnected)
        .help("Serial port")
    }

    private var hint: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Not Connected").font(.headline)
            Text("Connect the PicoCalc’s USB-C port, choose it above, and click Connect.")
            Text("OS-9 needs a shell on the port: type **shell i=/t1&** on the PicoCalc, or put **t1_shell=on** in /os9/os9.ini.")
        }
        .frame(maxWidth: 380, alignment: .leading)
        .padding()
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .allowsHitTesting(false)
    }

    private var statusBar: some View {
        HStack(spacing: 8) {
            Circle().fill(light).frame(width: 8, height: 8).accessibilityHidden(true)
            Text(verbatim: status).lineLimit(2).textSelection(.enabled)
            Spacer()
            if let paste = model.paste {
                if model.pasteIsStuck {
                    Text("Paste is waiting for OS-9 to echo it.")
                    Button("Send Without Waiting") { model.pasteWithoutEcho() }
                        .help("Bytes are lost if no program is reading them")
                } else {
                    ProgressView(value: paste.progress).frame(width: 120).accessibilityLabel("Pasting")
                }
                Button("Stop Paste") { model.cancelPaste() }
            }
        }
        .font(.callout)
        .controlSize(.small)
        .padding(.horizontal, 10)
        .frame(minHeight: 32) // the same with buttons in it, or the screen would move
    }

    private var light: Color {
        switch model.state {
        case .connected: .green
        case .waiting: .orange
        case .disconnected: model.problem == nil ? .secondary : .red
        }
    }

    private var status: String {
        if let problem = model.problem { return problem }
        switch model.state {
        case .connected(let path):
            return model.isSilent ? "Connected to \(path). Press Return for OS-9’s prompt." : "Connected to \(path)"
        case .waiting(let path, let reason):
            return "\(reason). Waiting for \(path) to come back."
        case .disconnected: return "Not connected"
        }
    }
}
