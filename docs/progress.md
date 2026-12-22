# Porting progress

**Next action** — begin M1 on Blair's MacBook Pro. Record the app revision and the pinned pico-os9 revision before running the [baseline](testing.md). The design and implementation guides are documentation only. No porting milestone has been verified yet.

## Milestone ledger

Use the [implementation plan](implementation-plan.md) for exit criteria. Update a row when work begins, a blocker changes or evidence is available. Use Planned, Active, Blocked or Verified. Record individual platform gaps separately.

| ID | Deliverable | Environment | Status | Evidence or first remaining check |
| --- | --- | --- | --- | --- |
| M1 | Swift baseline | Blair's MacBook Pro | Planned | Run existing tests and simulator |
| M2 | Library and fixture reader | Mac, Pi, Surface | Planned | Build C target and decode all fixtures |
| M3 | Stream parser | Mac, Pi, Surface | Planned | Compare incremental events |
| M4 | Grid and overlays | Mac, Pi, Surface | Planned | Compare 42 replays |
| M5 | History, keys and paste | Mac, Pi, Surface | Planned | Run API boundary cases |
| M6 | Behaviour comparison | Mac plus portable suite on Pi and Surface | Planned | Record last Swift reference and compare engines |
| M7 | Mac migration | Blair's MacBook Pro | Planned | Repeat M1 and device checks |
| M8 | Linux client | RPi-500Plus and Ubuntu amd64 | Planned | Verify each build and installation separately |
| M9 | Windows client | SurfacePro6 | Planned | Verify COM handling and installer |
| M10 | Release candidates | All claimed targets | Planned | Reproduce packages from one revision |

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
