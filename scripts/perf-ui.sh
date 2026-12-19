#!/bin/bash
# Runs build/LaochenStudio.app on a project in a debug-autoplay mode (play: in a loop, skim, drag) and prints
# main-thread latency (how late a 4 ms timer fires): what a person feels as lag. Usage: scripts/perf-ui.sh <mode> [pkg] [seconds]
cd "$(dirname "$0")/.."
mode=$1; pkg=${2:-build/m3-samples/Sample.laochen}; secs=${3:-9}
build/laochen app quit >/dev/null 2>&1; sleep 1
rm -f /tmp/lat-$mode.log
open --env LAOCHEN_DEBUG_AUTOPLAY=$mode --stderr /tmp/lat-$mode.log -a "$PWD/build/LaochenStudio.app" "$pkg"; sleep $secs
PID=$(pgrep -x LaochenStudio); cpu=$(top -l 2 -s 1 -stats cpu -pid $PID | tail -1)
build/laochen app quit >/dev/null 2>&1
echo "== $mode (cpu $cpu%)"; grep latency /tmp/lat-$mode.log | tail -3
