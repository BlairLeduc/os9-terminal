# Implementation milestones

Use the [architecture and machine-specific build instructions](design.md) with the [API contract](core-api.md), [test procedures](testing.md) and [progress log](progress.md). Each milestone should leave the current app buildable. Split a milestone into smaller signed commits where useful. Record the revision tested before moving work to another machine.

## M1 — Establish the Swift baseline

On Blair's MacBook Pro pin the current application revision and the pico-os9 revision from CI. Run the Mac baseline in the test guide. Record toolchain versions, command results and any pre-existing failures. Capture deterministic input streams and expected observations for behaviour outside the video dumps, especially palettes, history and paste.

**Exit** — another checkout can reproduce the baseline from the recorded revisions. Each skipped hardware case has an explicit follow-up.

## M2 — Build the portable test harness

Add the CMake entry point, C11 static library, CTest executable and SwiftPM Clang target described in design sections 2 and 6. Start with create, destroy, reset, info and blank-line access. Keep the app linked to Swift. Read PGFX fixtures from the existing directory, validate bounds and report the number of dumps per file. Separate fixture decoding from emulator comparisons.

**Exit** — create and destroy two independent terminals, inspect a blank 80×24 grid, parse all 14 files and reject a truncated fixture. Run on the Mac, Pi and Surface. A decoded fixture alone does not count as a screen comparison.

## M3 — Parse the stream

Port the selector table, incremental states, DWSet conditional parameter and GPLoad byte skipping. Add a private event collector for tests. Feed bytes singly, in one block and across every command boundary. Exercise partial-code discard on disconnect.

**Exit** — the same event sequence and pending state as the Swift parser for all parser vectors, including unknown selectors and payloads containing control bytes.

## M4 — Implement display state

Port glyph translation, palettes, attributes, cursor movement, erase, wrap, working areas and overlays. Add the video-memory comparison to the fixture runner. Keep the raw cell representation independent of cursor and blink drawing.

**Exit** — all 42 replays match at every dump. Additional tests compare six geometries, palette changes, invalid rectangles and overlay restoration.

## M5 — Finish shared behaviour

Implement the history ring and UTF-8 copy first. Then implement key mapping and paste filtering, balanced splitting, echo matching and cancellation. Add adapter conversion vectors for Unicode. Use the error and ownership rules in the API contract.

**Exit** — the input, history, copy and paste cases in the test guide pass. Prove that a read cannot release two paste pieces and that clearing history leaves the screen intact.

## M6 — Compare both engines

On the Mac drive Swift and C from one test target using identical ordered reads and explicit actions. Save short reproducible vectors for differences. Run the portable suite on all target environments and instrument supported builds.

**Exit** — no unexplained differences. Capture the last Swift reference commit and portable vectors before removing reference code. Keep the existing app on Swift until this point.

## M7 — Switch the Mac app

Introduce the Swift owner, snapshot selection state, adapt TerminalModel and retain the existing transport and views. Run the Mac baseline again, including the real-shell simulator. Keep the switch in a separately revertible commit. Remove redundant implementations only after their test coverage is preserved.

**Exit** — Mac tests, simulator, packaged app and PicoCalc checklist pass. Compare saved preferences and keyboard focus with M1.

## M8 — Linux desktop

On RPi-500Plus build the GTK window with a fake transport, then implement termios and udev, clipboard, history, settings and reconnect. Run pseudo-terminal and hardware tests. Build and install the arm64 package. Repeat build and install on Ubuntu amd64. Track Ubuntu separately if its environment is unavailable. Mint evidence is optional.

**Exit** — each claimed Linux target has a clean installation record and platform test results. A pending Ubuntu check does not prevent Windows development.

## M9 — Windows desktop

On SurfacePro6 build the Win32 window and DirectWrite grid with the fake transport. Add SetupAPI enumeration, overlapped COM I/O and cancellation, clipboard and settings. Check DPI changes, COM names above nine where available and shutdown during a pending read.

**Exit** — native tests, hardware checklist and per-user installer lifecycle pass on the Surface.

## M10 — Package and release

Add portable CI jobs as targets become available. Preserve the Mac simulator job. Prepare packages from one revision using design section 7. Check notices, corresponding source, checksums and upgrade behaviour. List exactly which OS and architecture combinations passed.

**Exit** — each release candidate has a reproducible build and evidence record. Publish only when requested.

## Native UI acceptance criteria

| Action | Mac | Linux and Windows |
| --- | --- | --- |
| Connect or disconnect | Connection menu, Command+D | Toolbar and Connection menu. Disable Connect without a port. Show Disconnect while retrying |
| Reset and appearance | Command+R and existing View options | Reset Screen, PicoCalc or CoCo 3 palette and starting colours. Identify settings that reset the display |
| Clipboard | Command+C/V/A | Ctrl+Shift+C/V and Edit menu with Select All. Disable Copy without selection and Paste when disconnected or busy |
| Local navigation | Command+Page Up/Down, Home/End | Scrollbar, wheel and View actions for page, start, end and clear. Reserve unmodified navigation for OS-9 |
| Help and status | Preserve existing Help and status | Show device, speed, connection state, error reason and paste controls. Explain shell startup and Escape in Help |

Use the native menu location on each desktop. Restore terminal focus after actions. Verify that menu shortcuts never leak bytes into the session. Make connection state readable without colour and expose visible text to accessibility tools.
