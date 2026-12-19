#!/bin/bash
# Meizu 17 Pro (m2091) WiFi self-healing watchdog for QCA6390 / ath11k (wlp1s0).
# Covers wpa_supplicant/dhclient death, lost DHCP lease, interface carrier loss,
# and (as a last resort) ath11k_pci reload. It cannot recover a full kernel hang.

PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
IFACE=wlp1s0
WPA_CONF=/etc/wpa-yyds.conf
MAC=90:f0:52:a9:5e:af
LOCK=/run/wifi-selfheal.lock
CHECK_INTERVAL=20
FAIL_THRESHOLD=3
RECOVER_COOLDOWN=45
DRIVER_RELOAD_COOLDOWN=300

exec 9>"$LOCK"
flock -n 9 || exit 0

log() {
    logger -t wifi-selfheal -- "$*"
    echo "$(date '+%F %T') $*"
}

net_ok() {
    [ -d "/sys/class/net/$IFACE" ] || return 1
    ip -4 -o addr show dev "$IFACE" 2>/dev/null | grep -q ' inet ' || return 1

    local gw
    gw=$(ip -4 route show default dev "$IFACE" 2>/dev/null | awk '{print $3; exit}')
    [ -n "$gw" ] && ping -c 1 -W 2 -I "$IFACE" "$gw" >/dev/null 2>&1 && return 0
    ping -c 1 -W 2 -I "$IFACE" 223.5.5.5 >/dev/null 2>&1 && return 0
    ping -c 1 -W 2 -I "$IFACE" 119.29.29.29 >/dev/null 2>&1 && return 0
    return 1
}

kill_net_clients() {
    pkill -f "wpa_supplicant .*-i $IFACE" 2>/dev/null || true
    pkill -f "dhclient.*$IFACE" 2>/dev/null || true
    sleep 1
}

restart_userspace() {
    log "restarting wpa_supplicant/dhclient on $IFACE"
    kill_net_clients
    ip link set "$IFACE" down 2>/dev/null || true
    ip -4 addr flush dev "$IFACE" 2>/dev/null || true
    ip link set "$IFACE" address "$MAC" 2>/dev/null || true
    ip link set "$IFACE" up 2>/dev/null || true
    iw dev "$IFACE" set power_save off 2>/dev/null || true
    wpa_supplicant -B -i "$IFACE" -c "$WPA_CONF" -D nl80211 >/dev/null 2>&1
    sleep 4
    dhclient -1 "$IFACE" >/dev/null 2>&1 || true
}

reload_driver() {
    log "reloading ath11k_pci driver"
    kill_net_clients
    modprobe -r ath11k_pci 2>/dev/null || true
    sleep 2
    modprobe pwrseq-qcom-wcn 2>/dev/null || true
    modprobe pci-pwrctrl-pwrseq 2>/dev/null || true
    modprobe phy-qcom-qmp-pcie 2>/dev/null || true
    sleep 2
    modprobe ath11k_pci 2>/dev/null || true
    for _ in $(seq 1 30); do
        [ -d "/sys/class/net/$IFACE" ] && break
        sleep 1
    done
    [ -d "/sys/class/net/$IFACE" ] || { log "interface $IFACE did not appear after reload"; return 1; }
    restart_userspace
}

FAILS=0
CONSEC_RECOVERIES=0
LAST_RECOVER=0
LAST_RELOAD=0

# Let m2091-wifi.service and DHCP settle before first check.
sleep 30

while :; do
    if net_ok; then
        FAILS=0
        CONSEC_RECOVERIES=0
        sleep "$CHECK_INTERVAL"
        continue
    fi

    FAILS=$((FAILS + 1))
    if [ "$FAILS" -lt "$FAIL_THRESHOLD" ]; then
        sleep 10
        continue
    fi

    NOW=$(date +%s)
    if [ $((NOW - LAST_RECOVER)) -lt "$RECOVER_COOLDOWN" ]; then
        sleep 10
        continue
    fi

    LAST_RECOVER=$NOW
    FAILS=0
    CONSEC_RECOVERIES=$((CONSEC_RECOVERIES + 1))
    log "connectivity check failed; recovery attempt #$CONSEC_RECOVERIES"

    if [ ! -d "/sys/class/net/$IFACE" ]; then
        if [ $((NOW - LAST_RELOAD)) -ge "$DRIVER_RELOAD_COOLDOWN" ]; then
            LAST_RELOAD=$NOW
            reload_driver
        else
            restart_userspace
        fi
    elif [ "$CONSEC_RECOVERIES" -ge 3 ] && \
         [ "$(cat "/sys/class/net/$IFACE/carrier" 2>/dev/null || echo 0)" != "1" ] && \
         [ $((NOW - LAST_RELOAD)) -ge "$DRIVER_RELOAD_COOLDOWN" ]; then
        LAST_RELOAD=$NOW
        reload_driver
    else
        restart_userspace
    fi

    # Give DHCP and the AP association a few seconds, then re-check.
    for _ in 1 2 3 4 5; do
        sleep 2
        if net_ok; then
            log "connectivity recovered"
            CONSEC_RECOVERIES=0
            FAILS=0
            break
        fi
    done
done