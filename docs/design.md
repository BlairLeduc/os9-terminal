# OS-9 Terminal for macOS, Linux and Windows

**Status — proposed implementation plan.** The current release is a Swift macOS app. The C interfaces, CMake targets, Linux and Windows applications and packaging steps below are build specifications. Only the existing Mac commands work in the current tree.

Build one portable C11 library for the behaviour of a NitrOS-9 display and keyboard on a PicoCalc's `/t1`. Link the same source into three native applications. Keep the current Mac user experience and use it as the reference during migration. The first release covers text, including text sent in graphics modes. Pixel graphics, a local shell, a VT emulation layer and changes to pico-os9 are outside this release.

Use the [implementation milestones](implementation-plan.md), [C API contract](core-api.md), [verification guide](testing.md) and [progress log](progress.md) alongside this design. See [AGENTS.md](../AGENTS.md) for repository conventions.

## 1. Where to work

| Work | Required development environment | Build and verify there |
| --- | --- | --- |
| macOS and original Swift behaviour | **Blair's MacBook Pro** | Swift 6, Apple Command Line Tools, SwiftPM, AppKit, SwiftUI, Core Text, Mac simulator and app bundle |
| Raspberry Pi and Linux desktop client | **RPi-500Plus** | Native C11, GCC, CMake, GTK 4, Cairo, Pango, libudev, Linux serial tests and Pi Debian package |
| Windows desktop client | **SurfacePro6** | MSVC, Windows SDK, CMake, Win32, Direct2D, DirectWrite, COM port tests and installer |

Use the named environment for platform-specific editing, compilation, debugging and acceptance. Start the core alongside the Swift reference on Blair's MacBook Pro. Compile and test each proposed core change on all three. A CI build supplements local tests. It cannot demonstrate that unplugging a PicoCalc works on a particular machine.

At each handoff, inspect the working tree, bring across the same Git commit and verify `git rev-parse HEAD`. Keep local edits safe. Transfer an explicit patch including new files if a commit is unavailable. Never transfer a build directory. Record the revision, environment name, OS release, architecture, compiler and test results. Check the actual machines before choosing minimum OS versions or promising binaries.

- On Blair's MacBook Pro record `sw_vers`, `uname -m`, `swift --version` and `clang --version`. Retain macOS 14 and Apple silicon as the current baseline.
- On RPi-500Plus record `cat /etc/os-release`, `dpkg --print-architecture`, `cc --version` and `pkg-config --modversion gtk4 libudev`. Target arm64 first. Treat armhf as a separate build and test decision.
- On SurfacePro6 use a Visual Studio developer PowerShell session. Record `Get-ComputerInfo -Property WindowsProductName,OsBuildNumber,OsArchitecture`, `cl` and `cmake --version`. Target x64 first.
- Verify Ubuntu on a clean amd64 installation or VM with a graphical session. Arrange an amd64 builder or VM before declaring that package supported. Record the exact release tested. A Pi build covers only its own architecture and userspace.
- **Linux Mint is optional.** No dedicated test hardware is available. Accept opportunistic VM or community testing. Leave Mint labelled unverified until evidence is available. It never blocks a release and needs no separate package or CI job.

## 2. Source and build boundaries

Keep the existing Mac paths to preserve release scripts, tests and history. Add the following alongside them. Names marked proposed identify new work.

```text
Package.swift                         Mac build, add COS9Terminal C target
Sources/OS9Display/                   Swift reference, then thin Swift wrapper
Sources/OS9Terminal/                  existing Mac UI and session controller
Sources/SerialLink/                   existing Mac serial implementation
Tests/OS9DisplayTests/Recordings/     single copy of the binary fixtures
CMakeLists.txt                        proposed portable build entry point
core/
  include/os9terminal.h               public C API
  src/internal.h                      private state and helpers
  src/{terminal,parser,screen,history,keys,paste}.c
  tests/                              C test executable and fixture reader
linux/                                GTK application, renderer, tty adapter, packaging
windows/                              Win32 application, renderer, COM adapter, installer
```

Use a static CMake library target named `os9terminal` and the same C sources in SwiftPM. Sharing source this way avoids installing a separate ABI-versioned DLL or shared object. Expose only `core/include`. Keep tests outside the C target. Use standard C11, fixed-width integers and explicit sizes. Avoid variable-length arrays, compiler-specific packing, POSIX calls and platform headers in the core. Compile Windows UI code as C++17 with RAII for handles and COM interfaces. Use C for GTK. No Qt dependency.

CMake should require 3.20 or later, enable C by default and enable C++ only for the Windows UI. Set C11 required with extensions disabled. Use CTest with `BUILD_TESTING`, plus `OS9_BUILD_DESKTOP` defaulting off. Add the matching desktop directory only when requested. Let the core build without a graphical session, Swift, GTK or Windows SDK UI libraries. Pass the absolute fixture directory to the test executable through `add_test`. Keep generated files under the already ignored `build/` directory.

## 3. Shared library contract

One opaque `os9_terminal` owns one session's parser, screen, overlays, history and paste state. The UI thread alone calls it. A serial worker transfers owned byte buffers to that thread in order. The library never calls GUI code, starts threads, reads the clock or opens a port.

### Proposed header outline

Wrap declarations in an include guard and C++ `extern "C"` guards. Include `stdint.h` and `stddef.h`. The following describes the intended data exchange.

```c
typedef struct os9_terminal os9_terminal;
typedef struct { uint8_t code, fg, bg, flags; } os9_cell;
typedef struct { uint8_t r, g, b; } os9_rgb;
typedef struct {
    uint8_t width;
    os9_cell cells[80];
    os9_rgb palette[16];
} os9_line;
typedef struct {
    uint8_t columns, rows, cursor_x, cursor_y, cursor_on, border;
    uint8_t area_x, area_y, area_width, area_height, mid_code;
    uint32_t history_count;
    uint64_t scrolled_off, bells;
} os9_screen_info;
typedef struct {
    size_t count;
    uint8_t bytes[120];
} os9_tx;

os9_terminal *os9_create(uint8_t colour_set, uint8_t blue);
void os9_destroy(os9_terminal *t);
void os9_reset(os9_terminal *t, uint8_t colour_set, uint8_t blue);
void os9_drop_partial(os9_terminal *t);
void os9_clear_history(os9_terminal *t);
int os9_feed(os9_terminal *t, const uint8_t *data, size_t n, os9_tx *out);
int os9_info(const os9_terminal *t, os9_screen_info *out);
int os9_get_line(const os9_terminal *t, int32_t y, os9_line *out);
uint32_t os9_unicode(uint8_t code);
int os9_copy_text(const os9_terminal *t, int x1, int y1, int x2, int y2,
                  char *utf8, size_t capacity, size_t *needed);
int os9_key(uint16_t key, uint8_t ascii, uint8_t modifiers, uint8_t *byte);
int os9_paste_begin(os9_terminal *t, const uint8_t *text, size_t n, os9_tx *out);
int os9_paste_skip_echo(os9_terminal *t, os9_tx *out);
void os9_paste_cancel(os9_terminal *t);
int os9_paste_status(const os9_terminal *t, size_t *sent, size_t *total);
```

- Define named constants for colours, modifiers, key identifiers and cell flags. Use bit 0 for underline and bit 1 for blink. Resolve reverse video when writing cells. A cell's code indexes the shared glyph map. Never infer Unicode from a raw serial byte.
- Return zero on success and named nonzero results for invalid arguments, unsupported key, busy, empty input, insufficient space and allocation failure. A valid key can produce byte zero. Creation returns NULL on failure. An idle paste reports zero totals. Clear output counts on entry and consume input synchronously. Copy paste data before returning. The caller owns every output and may release input immediately.
- Use zero-based coordinates. Live lines run from 0 to rows minus one. History runs from negative history count through −1, newest last. Reject invalid positions. Copy each visible line into caller storage once per frame. Limit access to its actual width. Provide a size query for UTF-8 copy with a null buffer and zero capacity. Include the trailing NUL in the required capacity. Never truncate a character.
- Bound memory before parsing. Allocate the live grid, up to 32 saved overlay frames and the history ring at creation, or reserve their backing storage then. A fixed 10,000-line array with the layout above costs about 4.3 MiB. Keep paste storage proportional to sanitised input, check arithmetic before allocation and free it on completion or cancellation. Allocation errors must leave the existing session usable. Do not allocate per received byte.

## 4. Behaviour to port

### Display stream

Use [CodeParser.swift](../Sources/OS9Display/CodeParser.swift) and [Screen.swift](../Sources/OS9Display/Screen.swift) as the initial specification. Preserve these behaviours in C tests before retiring the Swift implementations.

1. Consume bytes incrementally. Retain incomplete cursor coordinates, cursor switch, attribute, escape selector, parameter array and skipped buffer length across reads. Copy the entire escape length table including the pico-os9 extensions. Distinguish unknown selectors from recognised zero-argument commands. Discard an unknown selector and resume at the next byte.
2. Handle DWSet's conditional border byte when the first parameter is neither 0 nor 255. GPLoad has nine header bytes followed by a big-endian byte count from header offsets 7 and 8. Skip the payload without allocating it. Graphics operands must never appear as text. Twelve bytes suffice for the longest current parameter list.
3. Start at 80×24. Support 40×24 and 80×24 plus 40, 53, 64 and 80 columns at 32 rows. Preserve type-specific palettes, the working area relative to the window, cursor positioning, wrap, insert/delete, erasure, reverse, blink, underline, border, palette reset and bell count. Copy the Mac character translation including codes 0–31. Check rectangles in widened integers before calculating cell offsets.
4. Save parent state on overlay entry. Apply coordinates relative to the root working area, clip as the reference does and save underlying cells only when requested. Restore in reverse order. Ignore invalid rectangles, excess nesting and unmatched closes. Test overlapping saved and unsaved overlays.
5. Emit an internal paste observation for each completed display event. Use the original character byte, CR for a return and zero for other complete codes. Never match echo against escape parameters, skipped data or rendered Unicode.

### History and selection

Only capture a line when a downward scroll removes the top row of a full-width working area starting at the screen origin outside any overlay. Keep its original width and palette. Use a circular buffer and emulate the current eviction policy of dropping 1,000 oldest lines when adding to a full 10,000-line history. Increment the lifetime scroll counter once per captured line.

The UI tracks either follow-live mode or an absolute top line. Compute the visible offset by clamping the difference between the scroll counter and the anchor to available history. Use signed checked arithmetic when translating negative row indices. Preserve the anchor while output arrives. Typing or pasting returns to live view.

Store selection endpoints as absolute line and column pairs. Invalidate a selection when its start is evicted, selected content changes or a mode switch invalidates live coordinates. Retain selections that simply scrolled into history. Copy in reading order, include both endpoints, strip trailing spaces per row and join with LF. Convert to the clipboard's native line endings at the boundary. Support drag, edge autoscroll, double-click word/path, triple-click row and Select All including history.

### Keys and paste

Port [KeyMap.swift](../Sources/OS9Display/KeyMap.swift) and [PasteFeeder.swift](../Sources/OS9Display/PasteFeeder.swift) with their input tests. Map physical special keys and committed printable text separately. Send each key once. Resolve keyboard layout and AltGr before treating Alt as the CoCo modifier. Keep Shift precedence for modified arrows and functions. Test Return 0x0D, Backspace 0x08, forward Delete 0x7F, Ctrl+2 0x00, Ctrl+C 0x03, Ctrl+E and Shift+Escape 0x05, Escape 0x1B and F1/F2 0xB1/0xB2. Escape can end a shell.

Split paste conversion at the Unicode boundary. Use Foundation, GLib or Windows Unicode APIs in adapters for compatibility normalisation and diacritic folding. Feed the C paste API printable ASCII plus CR, LF and tab after mapping Unicode line separators, curly quotes and dash variants. Substitute a question mark for unrepresentable text using the Mac behaviour as the test reference. Test composed accents, combining marks, ligatures and emoji on all platforms. If native conversions differ, add explicit shared mappings for the failing cases.

In C, collapse CRLF to one CR, map lone LF to CR, expand tabs to eight-column stops and discard other controls including Escape and DEL. Empty results transmit nothing. Preserve the following flow control because SCF can drop unread data silently.

1. Send up to 120 sanitised bytes immediately. For longer input, split by line, attach leading blank lines to text where possible and divide oversized lines into balanced pieces of at most 120 bytes. Preserve a missing final newline.
2. Match echoed text case-insensitively in ASCII. Port the reference's split-run matching for pieces of at least 59 text bytes, repeated prompt detection for blank lines and end-of-line checks. Use bounded bitsets for matched prefix lengths. Include tests for unrelated output and cursor spaces.
3. A single feed can release at most one piece. Continue rendering the rest of the read without matching it against the newly released piece. Queue the returned bytes before processing the next read. Mark completion when the last piece is issued. Progress measures bytes issued, never confirmed delivery.
4. Use a monotonic UI timer. After five seconds without progress, offer wait, cancel or continue without echo. Only explicit consent enables blind sending. Send the next piece immediately and skip one outstanding echo each second thereafter. Preserve normal echo processing between ticks as in the Mac reference. Cancel the timer on completion. Ctrl+C or Ctrl+E cancels the paste before sending the signal. Disconnect cancels all pending paste work.

## 5. Native session and serial I/O

Keep serial implementations local to each platform. Use the same conceptual operations for enumeration, connect, set speed, write, disconnect and shutdown. Report ordered receive buffers, connection changes and diagnostic messages. Make the controller testable with a fake transport and clock.

| Event | Action | Result |
| --- | --- | --- |
| User connects | Stop previous session, validate selection, open exclusively, configure, reset live screen on success | Connected or disconnected with an actionable error |
| First byte arrives | Clear silent status, feed the full read, queue any paste output, beep once if bell count changed, invalidate view | Connected |
| Device vanishes or I/O fails | Close handle, discard pending writes and partial code, cancel paste, retain screen and history | Waiting with reason |
| Retry timer fires | Re-enumerate once per second, reopen only the requested device at the selected speed | Connected with display retained, or still waiting |
| User disconnects or quits | Invalidate session, stop timers, cancel I/O, release resources | Disconnected with retries disabled |
| User resets display or changes starting colours | Reset live grid, parser and overlays, retain history, bell and scroll counts, follow live | Connection unchanged |
| User clears history | Empty history, invalidate affected selections and follow live | Live grid unchanged |

Assign each connection attempt a monotonically increasing generation. Reject queued reads, closes, timers and asynchronous clipboard replies from older generations. Never replay writes across reconnects. Keep a single ordered queue per direction. Track partial writes by byte offset. Bound queues and report overflow as a connection error instead of losing input silently. Wake blocked workers during shutdown and release native objects only after their last callback. Do not block the UI waiting for incoming data.

Use raw 8N1, no software or hardware flow control, initially 115200 baud. Offer 300, 600, 1200, 2400, 4800, 9600, 19200, 38400, 57600 and 115200. Reject unsupported rates with an explanation. Apply changes to the current port and subsequent retries. On failure report the actual speed or close the port if its configuration is uncertain. Verify DTR/RTS behaviour on hardware, particularly across reopen. Opening a port must not send a probe or synthetic Return.

### Rendering and controls

Use a native window with port, speed, connection controls, status, paste progress and unobtrusive waiting/error messages. Include reset, colour set, white-on-blue, clear history, copy, paste, select all, connect at launch and help. Persist device choice, speed, colours and launch preference. Never persist scrollback or pasted text by default.

Measure a monospace font, fit the grid to the client area, centre it and snap edges to device pixels. Resize the glyphs without changing the remote geometry. Use the same transform for mouse hit testing. Draw the border, cell backgrounds, glyphs, underlines, selection and cursor. Use each history row's palette and width. Respect the cursor switch and draw the cursor only when its live cell is visible. Toggle blink approximately every 146.5 ms while blinking cells are visible. Invalidate cached metrics on DPI, font, geometry or size changes. Coalesce redraws, preserving every received byte.

Keep Command shortcuts on macOS. Use Ctrl+Shift+C/V for Linux and Windows clipboard actions. Keep Ctrl+C, Ctrl+E, Ctrl+A, Ctrl+W and plain navigation keys available to OS-9. Provide local scrollback shortcuts that do not consume the existing OS-9 modified keys. Test menu accelerators, focus traversal, dead keys, key repeat, screen scaling and keyboard-only operation. Label controls for accessibility.

## 6. Build and integrate by environment

Run commands from the repository root. The CMake commands assume the proposed targets have been added. Keep the Mac build independent of CMake for end users.

### Blair's MacBook Pro — baseline and migration

Before changing Swift, run the existing suite and record results. For simulator testing use the sibling pico-os9 checkout with the disks prepared as described in the [README](../README.md). Match the pico-os9 commit pinned in [CI](../.github/workflows/ci.yml) when comparing results.

```sh
tools/test.sh
tools/test.sh --sim
tools/make-app.sh --open
```

After adding the C target, install CMake for portable test development and run the following alongside the existing suite.

```sh
cmake -S . -B build/core-mac -DCMAKE_BUILD_TYPE=Debug -DBUILD_TESTING=ON
cmake --build build/core-mac
ctest --test-dir build/core-mac --output-on-failure
```

1. In [Package.swift](../Package.swift) add a Clang target named `COS9Terminal` with path `core`, sources `["src"]`, public headers `include`, excluding `tests`. Set the package C language standard to C11. Link it into the differential test target first. Keep the Swift implementation callable independently.
2. Introduce a Swift owner for the opaque pointer. Create it once, destroy it in deinit and confine mutations to the main actor. Use scoped buffer access. Do not mark a mutable pointer wrapper Sendable. The existing Screen is a value type. Audit copies, particularly the prior screen used for selection validation in [TerminalView.swift](../Sources/OS9Terminal/TerminalView.swift). Capture immutable selected text, dimensions and line numbers before mutations so old and new observations cannot alias.
3. Move [TerminalModel.swift](../Sources/OS9Terminal/TerminalModel.swift) to the wrapper. Feed each receive buffer once, use returned paste output, retain timers and user prompts in Swift. Keep SerialLink, IOKit, preferences, SwiftUI menus and AppKit drawing. Preserve the app identifier and settings keys.
4. Rerun all three existing commands. Check the packaged app on a real PicoCalc. Retire the Swift engine only when equivalent portable tests and Mac integration tests exist. Preserve reference vectors and the last Swift revision in the migration record.

### RPi-500Plus — Linux

Install development dependencies on Raspberry Pi OS. Use the same recipe for the Ubuntu verification build, checking package availability on the selected release.

```sh
sudo apt update
sudo apt install build-essential cmake ninja-build pkg-config libgtk-4-dev libudev-dev
cmake -S . -B build/linux -G Ninja -DCMAKE_BUILD_TYPE=Debug \
  -DBUILD_TESTING=ON -DOS9_BUILD_DESKTOP=ON
cmake --build build/linux
ctest --test-dir build/linux --output-on-failure
./build/linux/linux/os9-terminal
```

- Use CMake pkg-config imported targets for `gtk4` and `libudev`. Build executable target `os9-terminal` in the Linux subdirectory. Use GtkApplication, GTK controls, a focusable GtkDrawingArea with Cairo and Pango, input controllers, the GDK clipboard and GLib timers. Store a GLib key file under the user's XDG configuration directory.
- Enumerate tty devices using libudev. Prefer stable USB identity and a unique `/dev/serial/by-id` link where available. Display the current tty path and allow manual paths including pseudo-terminals. If identity is ambiguous, request a new selection instead of connecting to another board.
- Open with O_RDWR, O_NOCTTY, O_NONBLOCK and O_CLOEXEC. Request TIOCEXCL where supported. Configure termios raw mode, map rates to B constants and disable IXON, IXOFF, IXANY and CRTSCTS. Use poll with a wake pipe or GLib fd sources. Handle EINTR, EAGAIN, partial writes, hangup and removal. Drain readable data before reporting closure. Stop watching writable fds when no output is pending.
- On access denial show the device and suggest inspecting its owner, group and session ACL. Mention dialout only where it owns that port. Do not run the UI as root or widen global device permissions.
- Drive tests using a pseudo-terminal pair. Test discovery separately with real USB hardware. Verify desktop launch, clipboard, font scaling, unplug and reconnect on RPi-500Plus.

### SurfacePro6 — Windows

Install the Visual Studio Desktop development with C++ workload, Windows SDK, CMake and Ninja. In an x64 developer PowerShell with MSVC active, run the proposed build.

```powershell
cmake -S . -B build/windows -G Ninja -DCMAKE_BUILD_TYPE=Debug -DBUILD_TESTING=ON -DOS9_BUILD_DESKTOP=ON
cmake --build build/windows
ctest --test-dir build/windows --output-on-failure
& .\build\windows\windows\os9-terminal.exe
```

- Build a Unicode WIN32 executable with common controls, native menus, accelerators and a per-monitor DPI-aware manifest. Link the C target with user32, gdi32, comctl32, setupapi, d2d1, dwrite and ole32 as needed. Use Direct2D and DirectWrite for the grid. Recreate device-dependent resources after target loss. Handle WM_DPICHANGED, resizing and focus changes. Store preferences under LocalAppData.
- Use WM_KEYDOWN for special keys and WM_CHAR for committed characters. Suppress duplicate translations for handled shortcuts and control combinations. Handle AltGr and system menu activation deliberately. Use CF_UNICODETEXT for clipboard exchange.
- Enumerate COM devices through SetupAPI. Retain USB identity when available and display friendly name plus COM number. Use the `\\.\COM12` form for all port numbers. Open with CreateFileW, exclusive sharing and FILE_FLAG_OVERLAPPED. Configure DCB and COMMTIMEOUTS explicitly, including binary mode, parity, stop bits and flow control. Treat a timed zero-byte read separately from device removal.
- Give reads and writes separate OVERLAPPED structures and buffers. Cancel pending operations with CancelIoEx and observe completion before freeing storage. Post a private window message to drain an owned queue on the UI thread. Avoid sending raw pointers to a window that may already have closed.
- Test fake transport failures before hardware. On SurfacePro6 exercise a real COM port, busy access, cable removal during paste, reconnect, close during read, display scaling and keyboard operation. Include a COM number above nine when available.

## 7. Verification and delivery

### Reference tests

Port [RecordingTests.swift](../Tests/OS9DisplayTests/RecordingTests.swift) to a standalone C test. Read the existing 14 PGFX fixtures in binary mode. Check magic, lengths, big-endian words, operation boundaries and packed runs. Replay writes in chunks of 1, 7 and 100,000 bytes for 42 replays. At each dump compare the reference video-memory representation including cursor colour swap, character remapping and attribute bits. Require at least one dump per recording. Report fixture, chunk size, dump, row, column, expected and actual bytes on the first mismatch.

The recordings mask colour bits and do not encode every state transition. Add the following independent checks.

| Layer | Required evidence |
| --- | --- |
| Parser | All selectors and lengths, every split point of variable commands, unknown codes, truncated GPLoad, disconnect halfway through a command |
| Screen | Compare Swift and C dimensions, cells, full palettes, cursor, border, area, bells and history after each scripted input. Exercise all six geometries, 32 overlays, overflow, reset and mixed-width history |
| Input | Table-driven key/modifier cases, NUL, filtered controls, international layouts, 119/120/121-byte pastes, blank lines, split echoes, no echo and cancellation |
| Controller | Deterministic fake clock and transport for late events, reconnect, failed configuration, short writes, old timer events and shutdown |
| Native app | Selection while output scrolls, clipboard round trip, colour changes, blink, resize, high DPI, saved preferences and keyboard navigation |
| Hardware | Connect at 115200, press Return, run dir and ded, exit with Ctrl+E, verify a known multiline paste byte for byte, unplug/replug, power cycle and disconnect while waiting |

Use the Mac simulator for the long-paste overrun test. Preserve the existing check for lost bytes. On hardware use a known file and compare its content after accounting for OS-9 line endings. Record speed and device identity. Keep lower-speed pseudo-terminal results distinct from speeds verified on a PicoCalc.

Run the C suite with strict warnings on GCC, Clang and MSVC. Add AddressSanitizer and undefined-behaviour checks on supported Clang/GCC builds. Feed repeatable random and truncated byte streams with varying read boundaries. Assert bounded coordinates, valid palette indices and identical final display state across chunk sizes. Compare paste timing only with identical read boundaries.

### Implementation order and exit criteria

1. **Baseline on Blair's MacBook Pro.** Record the existing results and add missing Swift reference cases. Keep the current release build working throughout.
2. **Portable core.** Add CMake and the PGFX reader, then parser, screen, history, keys and paste in that order. Run the C suite in all three environments. Resolve every unexplained difference before switching the Mac app.
3. **Mac integration.** Switch to the wrapper. Require the existing Mac suite, simulator and hardware checklist to pass. Keep the change separately revertible.
4. **Linux client.** Complete the GTK UI and tty adapter on RPi-500Plus. Verify a clean Pi install and Ubuntu amd64 separately. Publish support claims only for verified targets. Linux Mint remains optional.
5. **Windows client.** Complete the Win32 UI, COM adapter and installer on SurfacePro6. Verify installation, upgrade, launch from the Start menu and removal under a standard user account.
6. **Release.** Build all deliverables for a release from the same tagged revision. Record any untested platform or hardware case explicitly. A platform awaiting verification can remain unreleased while the others ship.

### CI and packages

Keep the existing Mac simulator job and pinned pico-os9 revision. Add independent CMake/CTest jobs for macOS, Linux and Windows, plus desktop compile jobs on Linux and Windows. Run core tests without a display. Keep physical USB acceptance in the named environments. No Mint runner is required.

- **Mac** — retain [make-app.sh](../tools/make-app.sh) and [release.sh](../tools/release.sh), app icon, signing workflow and ZIP layout.
- **Linux** — add CMake install rules for the binary, desktop entry, icon, help and licence. Configure CPack DEB with package name, maintainer, version and automatic shared-library dependency detection. Build Release in a fresh directory per architecture and distro baseline, then run `cpack -G DEB` there. Inspect with `dpkg-deb --info` and test installation using apt on a clean target. Check GTK and libc dependencies before reusing a package across releases.
- **Windows** — build Release separately on SurfacePro6. Install the executable, icon, help and licence into a staging folder. Use a per-user installer such as Inno Setup with a stable application ID, Start menu shortcut and uninstaller. Choose a consistent MSVC runtime for the C and C++ targets. Verify dependencies on a clean system without Visual Studio and sign when a certificate is available.
- **All platforms** — retain the project's [GPLv3 licence](../LICENSE), provide corresponding source and build scripts with releases, review bundled third-party notices and supply checksums. Keep release notes specific about tested OS versions and architectures.

For each candidate record the tag and commit, environment, OS and architecture, toolchain versions, package filename, automated results, hardware steps, failures and skipped checks. This record distinguishes a successful compile from an application verified against a PicoCalc.
