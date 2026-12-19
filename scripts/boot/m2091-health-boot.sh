#!/bin/sh
# Record boot identity/health and preserve persistent kernel crash logs.
set -u

BASE=/var/lib/m2091-health
LOG=/var/log/m2091-health
CRASH=/var/log/m2091-crash
mkdir -p "$BASE" "$LOG" "$CRASH"

BOOT_ID=$(cat /proc/sys/kernel/random/boot_id 2>/dev/null || echo unknown)
TS=$(date '+%Y-%m-%d %H:%M:%S %z')

PREV_BOOT=""
STATUS="first-or-clean"
if [ -f "$BASE/boot-active" ]; then
    PREV_BOOT=$(cat "$BASE/boot-active" 2>/dev/null || echo unknown)
    STATUS="unclean"
fi

{
    echo "time=$TS"
    echo "boot_id=$BOOT_ID"
    echo "previous_boot_marker=$PREV_BOOT"
    echo "previous_boot_status=$STATUS"
    echo "kernel=$(uname -a)"
    echo "uptime=$(cat /proc/uptime 2>/dev/null || echo unavailable)"
    echo "cmdline=$(tr '\n' ' ' < /proc/cmdline 2>/dev/null || echo unavailable)"
    echo "mem_available_total_mb=$(free -m 2>/dev/null | awk '/^Mem:/{print $7 "/" $2}')"
    echo "cpuidle_driver=$(cat /sys/devices/system/cpu/cpuidle/current_driver 2>/dev/null || echo N/A)"
    echo "cpuidle_governor=$(cat /sys/devices/system/cpu/cpuidle/current_governor 2>/dev/null || echo N/A)"
    echo "ashmem_refcnt=$(cat /sys/module/ashmem_linux/refcnt 2>/dev/null || echo N/A)"
    echo "wifi_selfheal=$(systemctl is-active m2091-wifi-selfheal.service 2>/dev/null || true)"
    echo "waydroid_container=$(systemctl is-active waydroid-container.service 2>/dev/null || true)"
} > "$LOG/boot-${BOOT_ID}.txt"
chmod 0644 "$LOG/boot-${BOOT_ID}.txt" 2>/dev/null || true

# Preserve and copy pstore files before they can be consumed/cleared.
if [ -d /sys/fs/pstore ]; then
    for f in /sys/fs/pstore/*; do
        [ -f "$f" ] || continue
        bn=$(basename "$f")
        dst="$CRASH/$(date +%Y%m%d-%H%M%S)-${bn}"
        if cp -f "$f" "$dst" 2>/dev/null; then
            chmod 0644 "$dst" 2>/dev/null || true
            echo "pstore_saved=$dst" >> "$LOG/boot-${BOOT_ID}.txt"
        fi
    done
fi

if [ "$STATUS" = "unclean" ]; then
    echo "previous_boot_unclean=1" >> "$LOG/boot-${BOOT_ID}.txt"
    if [ -f "$LOG/heartbeat.log" ]; then
        cp -f "$LOG/heartbeat.log" "$CRASH/heartbeat-before-${BOOT_ID}.log" 2>/dev/null || true
    fi
fi

printf '%s boot_id=%s status=%s\n' "$TS" "$BOOT_ID" "$STATUS" >> "$LOG/boot-history.log"
printf '%s %s\n' "$TS" "$BOOT_ID" > "$BASE/boot-active"
chmod 0644 "$LOG/boot-history.log" "$BASE/boot-active" 2>/dev/null || true