#!/bin/sh
# Meizu 17 Pro (m2091): power key -> panel blank/wake via backlight.
# (DRM DPMS off->on is broken on this MSM DPU command-mode setup, so toggle
#  the DCS backlight between 0 and the saved brightness instead.)
# While blanked, also disable XInput slave pointers so touches cannot click
# through the dark screen; re-enable them on wake.
BL=/sys/class/backlight/meizu-m2091-backlight/brightness
STATE=/tmp/m2091-panel-dpms.state
TOUCH_STATE=/tmp/m2091-panel-touch-ids
: "${DISPLAY:=:0}"
export DISPLAY

touch_disable() {
    command -v xinput >/dev/null 2>&1 || return 0
    : > "$TOUCH_STATE" 2>/dev/null || return 0
    xinput list --short 2>/dev/null \
        | grep 'slave.*pointer' \
        | sed -n 's/.*id=\([0-9][0-9]*\).*/\1/p' \
        | while read -r id; do
            xinput disable "$id" 2>/dev/null && echo "$id" >> "$TOUCH_STATE"
        done
}

touch_enable() {
    command -v xinput >/dev/null 2>&1 || { rm -f "$TOUCH_STATE"; return 0; }
    if [ -f "$TOUCH_STATE" ]; then
        while read -r id; do
            [ -n "$id" ] && xinput enable "$id" 2>/dev/null
        done < "$TOUCH_STATE"
        rm -f "$TOUCH_STATE"
    fi
}

if [ -f "$STATE" ]; then
    lvl=$(cat "$STATE" 2>/dev/null)
    case "$lvl" in ''|*[!0-9]*) lvl=600 ;; esac
    echo "$lvl" > "$BL"
    rm -f "$STATE"
    touch_enable
else
    cur=$(cat "$BL" 2>/dev/null)
    case "$cur" in ''|*[!0-9]*|0) cur=600 ;; esac
    echo "$cur" > "$STATE"
    echo 0 > "$BL"
    touch_disable
fi
