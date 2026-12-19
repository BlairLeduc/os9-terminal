#!/usr/bin/env bash
# test.sh — every test that needs no hardware.
#
#   tools/test.sh           # the display codes, the serial layer and the app
#   tools/test.sh --sim     # and the app with a real NitrOS-9 shell (see os9-sim.sh)
#
# OS9_PICTURES=DIR saves pictures of the screens the --sim test sees.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
if [ "${1:-}" = --sim ]; then
    export OS9_SIM="${TMPDIR:-/tmp}/os9-sim-test.$$"
    log="$root/.build/os9-sim-test.log"
    mkdir -p "$root/.build"
    OS9_SIM_LINK="$OS9_SIM" tools/os9-sim.sh --fresh >"$log" 2>&1 &
    sim=$!
    trap 'kill "$sim" 2>/dev/null || true; rm -f "$OS9_SIM"' EXIT
    for _ in $(seq 100); do [ -e "$OS9_SIM" ] && break; sleep 0.2; done
    [ -e "$OS9_SIM" ] || { echo "test.sh: the simulator did not start" >&2; cat "$log" >&2; exit 1; }
else
    unset OS9_SIM
fi
swift test
if [ -n "${OS9_SIM:-}" ] && grep "bytes lost" "$log"; then
    echo "test.sh: a paste overran the simulated PicoCalc" >&2
    exit 1
fi
