#!/bin/sh
# Called by systemd ExecStop only on a clean shutdown.
set -u
BASE=/var/lib/m2091-health
mkdir -p "$BASE"
rm -f "$BASE/boot-active"
date '+%Y-%m-%d %H:%M:%S %z' > "$BASE/last-clean-shutdown"
chmod 0644 "$BASE/last-clean-shutdown" 2>/dev/null || true
sync