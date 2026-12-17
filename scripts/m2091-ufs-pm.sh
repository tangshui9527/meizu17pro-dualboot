#!/bin/sh
for d in /sys/devices/platform/soc*/1d84000.ufshc; do
  [ -d "$d" ] || continue
  [ -e "$d/auto_hibern8" ] && echo 0 > "$d/auto_hibern8" 2>/dev/null || true
  [ -e "$d/clkgate_enable" ] && echo 0 > "$d/clkgate_enable" 2>/dev/null || true
  [ -e "$d/rpm_lvl" ] && echo 0 > "$d/rpm_lvl" 2>/dev/null || true
  [ -e "$d/wb_on" ] && echo 0 > "$d/wb_on" 2>/dev/null || true
  [ -e "$d/power/control" ] && echo on > "$d/power/control" 2>/dev/null || true
done
