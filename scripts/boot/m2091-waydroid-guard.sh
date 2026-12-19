#!/bin/sh
# Service-level recovery for Waydroid (never touches device power/reboot).
set -u

BASE=/var/lib/m2091-waydroid
LOG=/var/log/m2091-health/waydroid-guard.log
LOCK=/run/m2091-waydroid-guard.lock
mkdir -p "$BASE" /var/log/m2091-health
[ -f "$BASE/autostart" ] || exit 0

if [ -f "$LOG" ] && [ "$(wc -c < "$LOG" 2>/dev/null || echo 0)" -gt 262144 ]; then
    mv -f "$LOG" "$LOG.1"
fi
log() { printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >> "$LOG"; }

# Avoid overlapping runs / repeated launches.
if ! mkdir "$LOCK" 2>/dev/null; then
    if [ -n "$(find "$LOCK" -mmin +2 2>/dev/null)" ]; then
        rmdir "$LOCK" 2>/dev/null || true
    else
        exit 0
    fi
    mkdir "$LOCK" 2>/dev/null || exit 0
fi
trap 'rmdir "$LOCK" 2>/dev/null || true' EXIT

if ! systemctl is-active --quiet waydroid-container.service; then
    log "waydroid-container inactive; starting"
    systemctl start waydroid-container.service >> "$LOG" 2>&1 || log "container start failed"
    sleep 2
fi

if pgrep -f "waydroid session start" >/dev/null 2>&1; then
    exit 0
fi
if pgrep -f "/home/tang/start-waydroid.sh" >/dev/null 2>&1; then
    exit 0
fi

log "Waydroid session missing; invoking start-waydroid.sh"
runuser -u tang -- env DISPLAY=:99 XDG_RUNTIME_DIR=/run/user/1000 \
    DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1000/bus \
    HOME=/home/tang USER=tang LOGNAME=tang \
    setsid /home/tang/start-waydroid.sh </dev/null >/tmp/start-waydroid.log 2>&1 &