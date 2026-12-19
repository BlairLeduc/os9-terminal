import SwiftUI

/// The Help menu's own item. A help book would need Xcode's tools and a page for each topic.
struct HelpButton: View {
    static let window = "help"
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Button("OS-9 Terminal Help") { openWindow(id: Self.window) }.keyboardShortcut("?")
    }
}

/// What is needed to use the app. README.md has the rest, and says the same of these.
struct HelpView: View {
    private static let keys = [
        ("Return, Tab, arrows", "The same. The left arrow rubs out, as Delete does"),
        ("Shift or Ctrl with an arrow", "As on a CoCo 3. macOS keeps Ctrl with an arrow for Mission Control, unless you turn that off in System Settings"),
        ("Page Up, Page Down, Home, End", "Shift with the up, down, left and right arrows"),
        ("Escape", "End of file. At a prompt, this ends the shell"),
        ("Ctrl+C", "Interrupt"),
        ("Ctrl+E or Shift+Escape", "Quit: stops most programs"),
        ("Ctrl+A", "The last line again"),
        ("Ctrl+W", "Pause output. Any key goes on"),
        ("Option", "The CoCo 3’s Alt, unless your keyboard needs it to type a character"),
        ("F1, F2", "F1, F2"),
    ]
    private static let scrolling = [
        ("⌘ Page Up, ⌘ Page Down", "A page at a time"),
        ("⌘ Home, ⌘ End", "The start of the history, and the end"),
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                section("Connecting") {
                    Text("1. Connect the PicoCalc’s USB-C port to the Mac.")
                    Text("2. Start a shell on the port: type **shell i=/t1&** on the PicoCalc. To have one each time it starts, put **t1_shell=on** in /os9/os9.ini.")
                    Text("3. Choose the port in the toolbar, click **Connect**, and press Return for OS-9’s prompt.")
                    Text("If the cable comes out or the PicoCalc is switched off, the app connects again when the port comes back. **Connection > Connect When Opened** connects when you open the app.")
                }
                section("Keys") { table(Self.keys) }
                section("Scrolling Back") {
                    Text("The last 10,000 lines that scrolled off the top are kept until you quit. Scroll with the trackpad, the wheel, or these keys. On a laptop, Page Up, Page Down, Home and End are Fn with an arrow.")
                    table(Self.scrolling)
                    Text("Typing goes back to the end. What a program clears or draws over is not kept.")
                }
                section("Copying and Pasting") {
                    Text("Drag to select, double-click for a word or path, or triple-click for a line. **Select All** takes the history too.")
                    Text("A long paste goes a line at a time, each when OS-9 has echoed the one before, because the port has no other way to say it is ready. If the echo stops, the app offers to send the rest without waiting. Text is lost if no program is reading it.")
                }
                section("Colours") {
                    Text("Colour numbers mean what they do on the PicoCalc’s screen, from 0 black to 15 white. For programs that expect the CoCo 3’s, where 0 is white and 2 is black, choose **View > Colour Set > CoCo 3**.")
                }
                section("If Something Is Wrong") {
                    Text("**No prompt.** Check that a shell is running on /t1, and that the speed is the port’s: 115200 unless you changed it. If Escape ended the shell, start another as above.")
                    Text("**The screen is garbled.** Choose **Connection > Reset Screen** (⌘R). This can follow listing a binary file, or a program that stopped half way.")
                    Text("**A program stops at once.** Some need a window, which a serial port is not. Pictures are not shown either: this terminal is text only.")
                }
                Link("More on GitHub, with the programs that have been tried",
                     destination: URL(string: "https://github.com/BlairLeduc/os9-terminal#readme")!)
            }
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: 600, alignment: .leading)
            .padding(24)
            .frame(maxWidth: .infinity)
        }
        .frame(minWidth: 420, minHeight: 300)
    }

    private func section(_ title: String, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
            content()
        }
    }

    private func table(_ rows: [(String, String)]) -> some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 16, verticalSpacing: 6) {
            ForEach(rows, id: \.0) { mac, meaning in
                GridRow {
                    Text(mac).fontWeight(.medium).frame(width: 190, alignment: .leading)
                    Text(meaning).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }
}
