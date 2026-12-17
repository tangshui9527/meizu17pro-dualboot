#!/bin/sh
# Meizu 17 Pro (m2091): power key -> panel blank/wake via backlight.
# (DRM DPMS off->on is broken on this MSM DPU command-mode setup, so toggle
#  the DCS backlight between 0 and the saved brightness instead.)
BL=/sys/class/backlight/meizu-m2091-backlight/brightness
STATE=/tmp/m2091-panel-dpms.state

if [ -f "$STATE" ]; then
    lvl=$(cat "$STATE" 2>/dev/null)
    case "$lvl" in ''|*[!0-9]*) lvl=600 ;; esac
    echo "$lvl" > "$BL"
    rm -f "$STATE"
else
    cur=$(cat "$BL" 2>/dev/null)
    case "$cur" in ''|*[!0-9]*|0) cur=600 ;; esac
    echo "$cur" > "$STATE"
    echo 0 > "$BL"
fi
