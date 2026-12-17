#!/bin/sh
# m2091 UFS stability workaround:
# The SM8250 UFS host loses its UniPro link when devfreq/simple_ondemand scales
# the UFS gear down after idle (PA_GENERIC_ERROR -> power-mode restore fails ->
# host reset/link startup fails, killing all UFS I/O). Keep the link at its
# boot-time high-speed configuration instead of letting clock scaling or LPM
# touch it.
for d in /sys/devices/platform/soc*/1d84000.ufshc; do
  [ -d "$d" ] || continue
  # Pin devfreq to 300 MHz while clock scaling is still active, then disable
  # UFS clock scaling / gear switching entirely. This is the root trigger.
  if [ -e "$d/clkscale_enable" ] && [ "$(cat "$d/clkscale_enable" 2>/dev/null)" != "0" ]; then
    df=/sys/class/devfreq/1d84000.ufshc
    if [ -d "$df" ]; then
      [ -e "$df/max_freq" ] && echo 300000000 > "$df/max_freq" 2>/dev/null || true
      [ -e "$df/min_freq" ] && echo 300000000 > "$df/min_freq" 2>/dev/null || true
    fi
  fi
  [ -e "$d/clkscale_enable" ] && echo 0 > "$d/clkscale_enable" 2>/dev/null || true
  [ -e "$d/auto_hibern8" ] && echo 0 > "$d/auto_hibern8" 2>/dev/null || true
  [ -e "$d/clkgate_enable" ] && echo 0 > "$d/clkgate_enable" 2>/dev/null || true
  [ -e "$d/rpm_lvl" ] && echo 0 > "$d/rpm_lvl" 2>/dev/null || true
  [ -e "$d/spm_lvl" ] && echo 0 > "$d/spm_lvl" 2>/dev/null || true
  [ -e "$d/power/control" ] && echo on > "$d/power/control" 2>/dev/null || true
done

# Also pin runtime PM of the UFS device WLUN and every SCSI LUN. Otherwise the
# SCSI midlayer still runtime-suspends/resumes the WLUN behind our back; on this
# board a failed link then makes ufshcd_err_handler resume the WLUN and the
# recovery path powers off the PHY (qmp_ufs_power_off), which faults with SError.
for s in /sys/class/scsi_device/*/device; do
  [ -e "$s/power/control" ] && echo on > "$s/power/control" 2>/dev/null || true
done
exit 0