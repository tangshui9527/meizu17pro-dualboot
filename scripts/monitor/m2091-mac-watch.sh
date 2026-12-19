#!/bin/sh
# On-demand Mac-side watcher for the m2091 phone.
# It is never auto-started by a LaunchAgent; run manually with start/stop or once.
set -u

PHONE="${PHONE:-root@192.168.31.17}"
INTERVAL="${INTERVAL:-30}"
FAIL_THRESHOLD="${FAIL_THRESHOLD:-3}"

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
BASE="${BASE:-$SCRIPT_DIR/../../logs/m2091-watch}"
LOG="$BASE/watch.log"
CRASH_DIR="$BASE/crash"
PIDFILE="${PIDFILE:-/tmp/m2091-mac-watch.pid}"
FAILFILE="$BASE/failcount"
DOWNFILE="$BASE/down-since"
SSH_OPTS="-o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=no"

mkdir -p "$BASE" "$CRASH_DIR"

now() { date '+%Y-%m-%d %H:%M:%S'; }
log() { printf '%s %s\n' "$(now)" "$*" >> "$LOG"; }
notify() {
    if [ "${NOTIFY:-1}" = "1" ] && command -v osascript >/dev/null 2>&1; then
        osascript -e "display notification \"$1\" with title \"m2091 monitor\"" >/dev/null 2>&1 || true
    fi
}

check_online() {
    ssh $SSH_OPTS "$PHONE" 'cat /proc/uptime' >/dev/null 2>&1
}

fetch_logs() {
    scp -q -o BatchMode=yes -o ConnectTimeout=5 -r "$PHONE:/var/log/m2091-crash/." "$CRASH_DIR/" 2>/dev/null || true
    scp -q -o BatchMode=yes -o ConnectTimeout=5 "$PHONE:/var/log/m2091-health/boot-history.log" "$BASE/boot-history.log" 2>/dev/null || true
    scp -q -o BatchMode=yes -o ConnectTimeout=5 "$PHONE:/var/log/m2091-health/heartbeat.log" "$BASE/heartbeat.log" 2>/dev/null || true
}

check_once() {
    if check_online; then
        if [ -f "$DOWNFILE" ]; then
            log "RECOVERED (down since $(cat "$DOWNFILE" 2>/dev/null || echo unknown))"
            notify "m2091 is back online"
            rm -f "$DOWNFILE"
            fetch_logs
        elif [ ! -f "$BASE/seen-online" ]; then
            log "ONLINE initial check"
            touch "$BASE/seen-online"
        fi
        echo 0 > "$FAILFILE"
        return 0
    fi

    fails=0
    [ -f "$FAILFILE" ] && fails=$(cat "$FAILFILE" 2>/dev/null || echo 0)
    fails=$((fails + 1))
    echo "$fails" > "$FAILFILE"

    if [ "$fails" -ge "$FAIL_THRESHOLD" ] && [ ! -f "$DOWNFILE" ]; then
        now_str=$(now)
        echo "$now_str (after $fails failed checks)" > "$DOWNFILE"
        log "DOWN detected after $fails failed checks"
        notify "m2091 appears offline"
    fi
    return 1
}

run_loop() {
    trap 'log "watcher stopped"; rm -f "$PIDFILE"; exit 0' INT TERM
    log "watcher started pid=$$ interval=${INTERVAL}s threshold=${FAIL_THRESHOLD}"
    while :; do
        check_once || true
        sleep "$INTERVAL"
    done
}

case "${1:-once}" in
    once)
        check_once
        ;;
    start)
        if [ -f "$PIDFILE" ] && kill -0 "$(cat "$PIDFILE" 2>/dev/null)" 2>/dev/null; then
            echo "already running: pid $(cat "$PIDFILE")"
            exit 0
        fi
        nohup "$0" loop >> "$LOG" 2>&1 &
        echo $! > "$PIDFILE"
        echo "started pid $(cat "$PIDFILE")"
        ;;
    stop)
        if [ -f "$PIDFILE" ]; then
            pid=$(cat "$PIDFILE" 2>/dev/null || true)
            if [ -n "$pid" ]; then
                kill "$pid" 2>/dev/null || true
                sleep 1
                kill -0 "$pid" 2>/dev/null && kill -9 "$pid" 2>/dev/null || true
            fi
            rm -f "$PIDFILE"
            echo "stopped"
        else
            echo "not running"
        fi
        ;;
    status)
        if [ -f "$PIDFILE" ] && kill -0 "$(cat "$PIDFILE" 2>/dev/null)" 2>/dev/null; then
            echo "running: pid $(cat "$PIDFILE")"
        else
            echo "not running"
        fi
        ;;
    loop)
        run_loop
        ;;
    *)
        echo "usage: $0 {once|start|stop|status}"
        exit 2
        ;;
esac