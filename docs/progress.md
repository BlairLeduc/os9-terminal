# Porting progress

**Next Pi check** — install the arm64 package on a clean Pi and run the PicoCalc checklist at 115200 baud. The Swift baseline and differential checks on Blair’s MacBook Pro are also pending.

## Milestone ledger

Use the [implementation plan](implementation-plan.md) for exit criteria. Update a row when work begins, a blocker changes or evidence is available. Use Planned, Active, Blocked or Verified. Record individual platform gaps separately.

| ID | Deliverable | Environment | Status | Evidence or first remaining check |
| --- | --- | --- | --- | --- |
| M1 | Swift baseline | Blair's MacBook Pro | Planned | Run existing tests and simulator |
| M2 | Library and fixture reader | Mac, Pi, Surface | Active | Pi builds and reads all 14 fixtures. Mac and Surface builds pending |
| M3 | Stream parser | Mac, Pi, Surface | Active | Pi selector and partial-read checks pass. Compare incremental events against Swift |
| M4 | Grid and overlays | Mac, Pi, Surface | Active | 42 Pi replays match. Mac and Surface runs pending |
| M5 | History, keys and paste | Mac, Pi, Surface | Active | Pi core and GTK input cases pass. Cross-platform comparison pending |
| M6 | Behaviour comparison | Mac plus portable suite on Pi and Surface | Planned | Record last Swift reference and compare engines |
| M7 | Mac migration | Blair's MacBook Pro | Planned | Repeat M1 and device checks |
| M8 | Linux client | RPi-500Plus and Ubuntu amd64 | Active | Pi build, virtual serial and staged desktop launch pass. Clean Pi install, physical USB and Ubuntu pending |
| M9 | Windows client | SurfacePro6 | Planned | Verify COM handling and installer |
| M10 | Release candidates | All claimed targets | Active | Local Pi package built and inspected. Clean install and release verification pending |

Linux Mint has no dedicated test hardware. Record optional VM or community results with the tested release. Missing Mint evidence never blocks a milestone.

## Handoff record template

Append a dated entry for each meaningful handoff. Record the commit actually tested, which may precede the log update. Mark a dirty test tree explicitly and repeat against a clean revision before release.

```text
Date and milestone
Branch and tested commit
Environment, OS, architecture, compiler and build mode
Simulator revision or device and baud rate, if applicable
Changes and decisions
Commands run and observed results
Failures, reproduction steps and skipped checks
Evidence location or package checksum
Next action and target environment
```

Use the same revision on each machine when diagnosing differences. Link durable test results where available. Keep private credentials, local device identifiers and raw session captures out of Git.

## 2026-12-22 — Raspberry Pi build and virtual serial verification

Built the C port and GTK client on **RPi-500Plus** for the Pi deliverable, ahead of the
Mac baseline and differential milestones. Branch `t3/raspberry-pi-terminal`, source
revision `8e8d319a5dbd994dc98167f238387ac294834db1`. Raspberry Pi OS with Debian 13.8
(trixie), arm64, GCC 14.2.0, CMake 3.31.6, GTK 4.18.6 and libudev 257. Development
packages were extracted into the worktree for the build.

- Debug and Release CTest passed with GCC warnings treated as errors. All 42 PGFX replays
  matched their NitrOS-9 dumps. Core tests also passed with AddressSanitizer and
  UndefinedBehaviorSanitizer.
- Linux pseudo-terminal tests passed for 115200 and 300 baud configuration, all 256 byte
  values, partial writes, a full transmit queue, hangup and shutdown.
- The GTK smoke test passed with the packaged executable on a private X display. It
  covered keyboard bytes, clipboard copy, Unicode paste, echo pacing, timeout without
  transmission, interruption, reconnect during paste, and shutdown. The staged desktop
  entry launched on the Pi’s Wayland session.
- CPack produced `build/pi-release/os9-terminal_1.0.0_arm64.deb`. Package inspection,
  extraction and an apt dependency simulation passed. SHA-256 is
  `22fdfed7ace0bac00e75380582ec2b54b1dfbf7159a0bc389f7ba70b9ddcee54`.

The user reported that the 1.0.0 package checked out after receiving the install command.
No PicoCalc serial device was attached during the automated checks. Hardware discovery, DTR/RTS, cable and power-cycle
behaviour, and a real shell and paste remain to be tested. A clean system package install,
upgrade and removal, interactive high-DPI and selection checks, Swift comparisons, Surface
and Ubuntu amd64 verification remain pending.

### 1.1.0 release preparation

On RPi-500Plus, `tools/package-debian.sh` built the arm64 package from
`585f8f596756fb13dbf8531469a9a4d202498e7a` in a fresh Release directory.
Both CTest suites passed, and the Debian metadata reported version 1.1.0 and architecture
arm64. The [release guide](releasing.md) describes building both packages from the
same merged revision. The ad-hoc macOS app build is checked in CI. The signed and
notarized ZIP still needs to be built on Blair’s MacBook Pro after merge.
