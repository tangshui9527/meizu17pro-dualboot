#!/bin/sh
# Lightweight periodic heartbeat for the m2091 health monitor.
set -u
LOG=/var/log/m2091-health/heartbeat.log
mkdir -p /var/log/m2091-health

if [ -f "$LOG" ] && [ "$(wc -c < "$LOG" 2>/dev/null || echo 0)" -gt 524288 ]; then
    mv -f "$LOG" "$LOG.1"
fi

TS=$(date '+%Y-%m-%d %H:%M:%S')
UPTIME=$(cut -d' ' -f1 /proc/uptime 2>/dev/null || echo N/A)
LOAD=$(cut -d' ' -f1-3 /proc/loadavg 2>/dev/null || echo N/A)
MEM=$(free -m 2>/dev/null | awk '/^Mem:/{print $7 "/" $2}')
WIFI_STATE=$(cat /sys/class/net/wlp1s0/operstate 2>/dev/null || echo N/A)
WIFI_IP=$(ip -4 -o addr show wlp1s0 2>/dev/null | awk '{print $4}' | head -1)
CPUIDLE=$(cat /sys/devices/system/cpu/cpuidle/current_driver 2>/dev/null || echo off)
ASHMEM=$(cat /sys/module/ashmem_linux/refcnt 2>/dev/null || echo N/A)
QUARK=0
pgrep -f com.quark.clouddrive >/dev/null 2>&1 && QUARK=1
WAYDROID=$(systemctl is-active waydroid-container.service 2>/dev/null || true)

printf '%s uptime=%s load=%s mem_avail_total_mb=%s wifi=%s ip=%s cpuidle=%s ashmem_ref=%s waydroid=%s quark=%s\n' \
    "$TS" "$UPTIME" "$LOAD" "$MEM" "$WIFI_STATE" "${WIFI_IP:-none}" "$CPUIDLE" "$ASHMEM" "$WAYDROID" "$QUARK" >> "$LOG"
chmod 0644 "$LOG" 2>/dev/null || true