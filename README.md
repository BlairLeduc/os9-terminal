<img src="assets/AppIcon.png" width="64" height="64" alt="">

# OS-9 Terminal

A terminal for macOS and Raspberry Pi that understands OS-9 (NitrOS-9 Level 2) display codes, for a shell on the
serial port (`/t1`) of a PicoCalc running [pico-os9](https://github.com/BlairLeduc/pico-os9). Text only, so far.

See the [cross-platform design](docs/design.md) and [verification record](docs/progress.md).

## macOS installation

Download the zip from [Releases](https://github.com/BlairLeduc/os9-terminal/releases), open it,
and drag **OS-9 Terminal** to Applications. It is for Macs with Apple silicon.

## macOS build and run

The app needs macOS 14 or later. To build it, the Command Line Tools with Swift 6 are enough;
Xcode is not needed.

```sh
tools/make-app.sh --open     # builds build/OS-9 Terminal.app, and opens it
tools/test.sh                # tests; no hardware needed
tools/test.sh --sim          # also drives the app with a real NitrOS-9 shell
```

GitHub runs `tools/test.sh --sim` on every pull request, with the pico-os9 commit named in
`.github/workflows/ci.yml`.

On the PicoCalc, start a shell with `shell i=/t1&`, or at boot with `t1_shell=on` in
`/os9/os9.ini`. In the app choose the port, click **Connect** and press Return for the prompt.
If the cable comes out or the PicoCalc is switched off, the app connects again when the port
comes back. **Help > OS-9 Terminal Help** has what you need while using it.

Without a PicoCalc, `tools/os9-sim.sh` runs pico-os9's kernel on the Mac, with its `/t1` at
`/tmp/os9-t1`: choose **Other Device…** and type that. It needs a pico-os9 checkout beside
this one, which it only reads, with the disks that its `tools/fetch-os9.sh` fetches.

Checked on a PicoCalc on 2026-12-18, at 115200: the shell, `ded`, Ctrl+E, a 13,392-byte
paste that arrived whole, the cable pulled out and put back, and the PicoCalc switched off and
on. On 2026-12-19: scrolling back, and copying from the history to paste into a program. Other
speeds have only been tried on a pseudo-terminal.

## Raspberry Pi build and run

Build on 64-bit Raspberry Pi OS with a graphical desktop. The build and pseudo-terminal
tests were run on Debian 13 (trixie) arm64. See the [verification record](docs/progress.md)
for hardware checks still pending.

```sh
sudo apt install build-essential cmake ninja-build pkg-config libgtk-4-dev libudev-dev
cmake -S . -B build/linux -G Ninja -DCMAKE_BUILD_TYPE=Release -DOS9_BUILD_DESKTOP=ON
cmake --build build/linux
ctest --test-dir build/linux --output-on-failure --no-tests=error
./build/linux/linux/os9-terminal
```

To build and install a Debian package from that build:

```sh
(cd build/linux && cpack -G DEB)
sudo apt install "./build/linux/os9-terminal_$(cat VERSION)_arm64.deb"
```

Open **OS-9 Terminal** from the application menu. Select the serial port or enter its device
path, choose 115200 baud, click **Connect**, and press Return after starting the shell on the
PicoCalc. If a USB device has no unique identity, select it again after unplugging it.
The app also accepts pseudo-terminal paths.

Use **Ctrl+Shift+C/V** for the clipboard and **Ctrl+Shift+Page Up/Down** or
**Ctrl+Shift+Home/End** for local scrollback. F6 moves focus to the port field.
**Help > Terminal Help** lists the Linux controls.

## Keys

| Mac | OS-9 |
|---|---|
| Return, Tab, arrows | `$0D`, `$09`, `$0C` up, `$0A` down, `$08` left, `$09` right; Shift and Ctrl as on a CoCo 3 |
| Delete, left arrow | `$08`, which deletes |
| Escape | `$1B`, end of file. **At a prompt it ends the shell**, as on any OS-9 |
| Ctrl+C, Ctrl+E | interrupt, quit. Shift+Escape is quit too, as on the PicoCalc |
| Ctrl+A, Ctrl+W | the last line again; pause output |
| Option | the CoCo 3's Alt (bit 7), unless your keyboard needs it to type an ASCII character |
| Page Up, Page Down, Home, End | Shift with the up, down, left and right arrows, as on the PicoCalc |
| F1, F2 | `$B1`, `$B2` |

In Shell+ the up arrow shows an earlier line, and Ctrl+A takes it. macOS keeps Ctrl with an
arrow for Mission Control, unless that is turned off in System Settings.

## Scrolling back and copying

The last 10,000 lines that scrolled off the top are kept, until the app quits. Scroll with the
trackpad or wheel, or with ⌘ and Page Up, Page Down, Home or End (on a laptop, Fn+⌘ and an
arrow). The view stays where you put it while more output comes, and typing goes back to the
end. **View > Clear History** empties it.

Drag to select, double-click for a word or path, or triple-click for a line. Dragging past the
top or bottom scrolls, and Select All takes the history too.

What a program clears or draws over did not scroll off, and is not kept. A full-screen program
that scrolls the whole screen adds lines, like any other.

## Pasting

`/t1` has no flow control. Its driver holds 512 bytes, and SCF behind it only 256 that no
program has read, after which bytes are dropped. So a paste goes a line at a time, each when
OS-9 has echoed the one before. If no echo comes for 5 seconds the app asks: a program that
echoes nothing has to be sent to blind. A paste of up to 120 bytes goes at once. Tabs become
spaces, since `$09` is a cursor key, and other control characters are left out. `uemacs` does
not echo in a way the app can follow, so a longer paste into it waits and then asks.

A line can be longer than a program reads at once, which is 128 characters for `build` and 200
for the shell. The program takes it in parts: the shell runs each as a command, and `build`
joins them again. But a line of exactly 128 characters, or a multiple of that, ends `build`,
as a blank line does.

## Which programs send display codes to /t1

Tried on the simulator on 2026-12-18 with the NitrOS-9 3.3.0 and EOU 1.0.1 disks. `/t1`
answers `SS.ScSiz` (80x24) and SCF's own calls, and refuses every call that only a window
answers. Programs do one of these:

| | Programs |
|---|---|
| Full screen, as in a window | `ded`, `scred`, `uemacs`, `vim` (T/S Edit), `csled` in colour, `browse` with overlays, `trek`, `battleship` |
| Open a graphics window, and their text shows | `ed` 3.1, `chess` |
| Send a few codes | `basic09`, `fcolor`, `bcolor`, `border`, `sttr1`, `blackjack`, `minted` |
| Plain text | the shell, `dir`, `procs`, `mdir`, `mfree`, `pmap`, `smap`, `tmode`, `help`, `edit`, `list` |
| Stop, having asked for a window (`SS.ScTyp` `$93`, `SS.FBRgs` `$96`, `SS.WnSet` `$86`) | `ved`, `bedit`, `sled`, `vu`, `md`, `klondike`, `solitaire`, `yahtzee`, `cyrus`, `montype` |
| Start, but are no use here | `gshell`, `tsedit` |

These were started, and not used at length. `tools/os9-sim.sh -- --log FILE` lists the calls
`/t1` refuses, for trying others.

## How it differs from a window

- Nothing goes back to a program, so a code NitrOS-9 would refuse with an error does nothing.
- `DWSet` works, and changes the number of columns; a second one needs no `DWEnd` before it.
  Graphics windows (types 5-8) are text screens of the same size, and drawing is ignored.
- Colours are `/term`'s, from 0 black to 15 white. **View > Colour Set** has the CoCo 3's
  instead, where 0 is white and 2 is black, for programs that send a colour number and
  expect those, and **View > Starting Colours** has white on blue. A program that opens a
  window with `DWSet` gets the colours of the type it asks for, whichever is chosen: the
  CoCo 3's for 1, 2 and 5-8, as on `/term`.
- `dump` is for binary files: sent raw, as `dmem` does, they are codes like any others.
  **Reset Screen** (⌘R) puts things right.

## Releases

See the [release guide](docs/releasing.md) to build the macOS ZIP and Debian arm64 package from the same revision.

## The parts

- `Sources/OS9Display`: the parser, the screen, the keys and paste pacing. No UI, no serial.
- `Sources/SerialLink`: finding, opening and reopening ports, on a thread of its own.
- `Sources/OS9Terminal`: the Mac app.
- `core`: the portable C11 parser, display, history, keys and paste engine.
- `linux`: the GTK 4 app, Linux serial adapter and Debian packaging.
- `Tests/OS9DisplayTests/Recordings`: what NitrOS-9 3.3.0 drew for the same bytes, recorded
  in XRoar by pico-os9's `tools/record-gfx.py`, and copied from there.

GPL-3.0, like pico-os9, from whose `os9_win.c`, `console_fb.c`, `os9_keymap.c` and
`host_main.c` the behaviour here comes. No third-party code or fonts.
