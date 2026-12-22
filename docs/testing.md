# Verification guide

Run commands from the repository root. The Swift suite, portable CTest suite and Linux pseudo-terminal tests are available. Swift/C differential testing and the Windows application suite are planned. Follow [design section 6](design.md#6-build-and-integrate-by-environment) for prerequisites and configure commands.

## Baseline on Blair's MacBook Pro

Record the app commit and the pico-os9 revision pinned in [CI](../.github/workflows/ci.yml). Prepare its disks using the [README](../README.md). With an isolated test configuration run these commands.

```sh
git rev-parse HEAD
swift --version
tools/test.sh
tools/test.sh --sim
tools/make-app.sh --open
```

Confirm the realShell test actually ran with the simulator. A normal run skips it. Check for lost bytes and retain the simulator log on failure. To diagnose rendering, set OS9_PICTURES to an empty output directory for the simulator run. Repeat after switching the Mac wrapper.

## Portable tests from M2 onward

After configuration, run both commands in the selected environment. Replace DIR with the build path below.

```sh
cmake --build DIR
ctest --test-dir DIR --output-on-failure --no-tests=error
```

| Machine | DIR | Extra checks |
| --- | --- | --- |
| Blair's MacBook Pro | build/core-mac | Swift versus C, simulator and app |
| RPi-500Plus | build/linux | GTK, pseudo-terminal and arm64 install |
| SurfacePro6 | build/windows | MSVC x64, Win32, installer and COM I/O |
| Ubuntu amd64 | build/linux | Separate clean build, dependencies and desktop launch |

On Clang or GCC repeat in a fresh Debug directory with address and undefined-behaviour sanitizers, frame pointers and sanitizer linker flags. Fail on diagnostics. Keep test assertions active in Release. Never count a missing fixture or empty suite as a pass.

The optional Linux GUI smoke test uses a private X display and a temporary configuration.
Install Python 3, Xvfb, xdotool and xclip to run it. It exercises GTK with a pseudo-terminal
and requires no PicoCalc.

```sh
dbus-run-session -- python3 linux/tests/gtk_smoke.py build/linux/linux/os9-terminal
```

## Two independent comparisons

1. **Recorded hardware state.** Follow [RecordingTests.swift](../Tests/OS9DisplayTests/RecordingTests.swift). Replay chars, tblink, tctrl, tinsdel, toverlay and ttext at 40 and 80 columns plus tblink and textdraw without suffixes. Use 1, 7 and 100000 byte reads per write. Require 42 successful replays and at least one comparison per replay. Report the first differing dump and cell. Reject bad lengths and incomplete runs.
2. **Swift versus C.** Run each action twice from identical starting colours. Supply exactly the same receive boundaries, key/modifier inputs, paste actions, resets and disconnects. Compare every public field, line width, palette entry, cell, copied UTF-8 result, issued byte span and progress after each action. Compare fields individually to avoid struct padding. Preserve the shortest failing sequence, its seed, action index and both observations. Never regenerate expected results from the implementation being tested.

After M6 keep portable vectors with the reference revision and expected results. The PGFX dumps omit history and part of the colour state. Keep both comparisons represented in regression coverage.

## Minimum regression cases

| Stimulus | Expected observation |
| --- | --- |
| Feed hex 41 0D 0A 42 | A and B at column zero on successive rows. Cursor at (1,1) |
| Feed 02 21, drop partial, feed 41 on a fresh grid | Mid-code clears. A appears at origin |
| Send a GPLoad containing printable and escape bytes followed by Z | Only Z prints. Test each boundary and zero payload |
| Open 32 overlays then one more | Extra overlay ignored. Close in reverse order and compare saved cells |
| Capture 10,001 eligible lines | 9,001 retained, counter 10,001. Clear history and confirm counter unchanged |
| Select reversed endpoints across different widths and palettes | Correct reading order and accented UTF-8. Short buffer reports required size |
| Ctrl+2, Ctrl+C, Ctrl+E, Escape, Shift+Escape | Bytes 00, 03, 05, 1B, 05 respectively, once each |
| Paste 119, 120 and 121 printable bytes | First two finish immediately. Last splits into 61 and 60 bytes |
| Paste three echoed lines longer than 120 bytes combined, each under the limit. Supply both first echoes in one read | Only the second piece is released. Require a fresh echo before issuing the third |
| Stop echo, advance fake clock past five seconds | Prompt without transmitting. Cancel stops output. Explicit blind mode skips an echo and continues at one-second ticks |
| Disconnect mid-command and mid-paste, inject late callbacks | No stale bytes, writes or prompts. Retry only the selected device. Manual disconnect stops retries |

## Native acceptance

- With a fake transport test empty device list, busy port, access denied, short writes, failed speed change, queued close and shutdown. Run the POSIX pseudo-terminal cases where supported. Test every byte in both directions and preserve order.
- Open the installed app outside the build tree. Verify focus, layout changes, DPI scaling, blink, palettes, copy, word/path and line selection, drag autoscroll and scrollback anchoring. Test accents, emoji, smart quotes, tabs and CRLF with the same clipboard samples on all machines.
- On a PicoCalc start a dedicated shell with `shell i=/t1&`. Connect at 115200 and press Return. Run dir and ded, use Ctrl+E, then paste known multiline text into a temporary test file using a line-oriented editor. Compare contents after normalising line endings. Disconnect the cable mid-paste, reconnect and power cycle. Verify no unsent text resumes.
- Check fresh install, upgrade and removal on each claimed platform. Record OS, architecture, package version, device, speed and observed results in the [progress log](progress.md). Keep simulator, virtual port and physical hardware evidence separate. Mint is optional.
