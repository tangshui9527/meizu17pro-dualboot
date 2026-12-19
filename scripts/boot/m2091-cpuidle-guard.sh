#!/bin/sh
# Disable the deep PSCI rail-collapse idle state (state1), keep WFI (state0).
set -u
LOG=/var/log/m2091-health/cpuidle-guard.log
mkdir -p /var/log/m2091-health
out=""
for c in /sys/devices/system/cpu/cpu[0-9]*/cpuidle/state1; do
    [ -d "$c" ] || continue
    n=$(basename "$(dirname "$(dirname "$c")")")
    name=$(cat "$c/name" 2>/dev/null || echo unknown)
    echo 1 > "$c/disable" 2>/dev/null || true
    out="$out $n:${name}:disable=$(cat "$c/disable" 2>/dev/null || echo '?')"
done
printf '%s cpuidle-guard%s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$out" >> "$LOG"
exit 0