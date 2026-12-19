#!/usr/bin/env bash
# os9-sim.sh — a pretend PicoCalc: NitrOS-9's shell on a pseudo-terminal, as on /t1.
#
#   tools/os9-sim.sh                 # NitrOS-9 3.3.0, from pico-os9's roms/
#   tools/os9-sim.sh my.dsk          # a copy of your own image
#   tools/os9-sim.sh --fresh [...]   # start again from the original
#   tools/os9-sim.sh [my.dsk] -- --log refused.log   # the rest goes to os9-sim
#
# Then connect OS-9 Terminal to /tmp/os9-t1 (Other Device...). Ctrl-C here stops it.
# Needs a pico-os9 checkout: ../pico-os9, or $PICO_OS9. It is only read from; the build
# and the disk copy are in .build/os9-sim here.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
pico="${PICO_OS9:-$root/../pico-os9}"
out="$root/.build/os9-sim"
link="${OS9_SIM_LINK:-/tmp/os9-t1}"
fresh=0 disk=
while [ $# -gt 0 ]; do
    case "$1" in
        -h|--help) awk 'NR > 1 { if (!/^#/) exit; sub(/^# ?/, ""); print }' "$0"; exit 0 ;;
        --fresh) fresh=1 ;;
        --) shift; break ;;
        *) disk="$1" ;;
    esac
    shift
done
[ -d "$pico/src/core" ] || { echo "os9-sim.sh: no pico-os9 at $pico; set PICO_OS9" >&2; exit 1; }
disk="${disk:-$pico/roms/nos96309l2v030300coco3_40d_1.dsk}"
mkdir -p "$out"
cc -O2 -std=gnu11 -w -I"$pico/src/core" -o "$out/os9-sim" "$root/tools/os9-sim/os9_sim.c" "$pico"/src/core/*.c
copy="$out/$(basename "$disk")"
if [ "$fresh" = 1 ] || [ ! -f "$copy" ]; then
    cp -c "$disk" "$copy" 2>/dev/null || cp "$disk" "$copy"
    chmod u+w "$copy"
fi
exec "$out/os9-sim" --link "$link" "$@" "$copy"
