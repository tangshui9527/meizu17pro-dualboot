#!/system/bin/sh
# Flyme (boot slot) -> Debian (recovery slot).
# Writes the Android BCB command "boot-recovery" into misc so ABL boots the
# recovery partition (Debian) on next reset. Flyme is rooted via Magisk:
#   su -c "sh /data/local/tmp/to-linux.sh"
# Run as root in Flyme; NEVER run from initramfs.
set -e

MISC=/dev/block/bootdevice/by-name/misc
[ -e "$MISC" ] || { echo "missing $MISC"; exit 1; }

echo "writing BCB boot-recovery to $MISC (next boot -> recovery partition = Debian)..."
printf 'boot-recovery' | dd of="$MISC" bs=1 conv=fsync
sync

hex=$(dd if="$MISC" bs=13 count=1 2>/dev/null | od -An -tx1 | tr -d ' \n')
if [ "$hex" != "626f6f742d7265636f76657279" ]; then
    echo "FATAL: BCB verify failed ($hex), NOT rebooting"
    exit 1
fi
echo "BCB written OK; rebooting into Debian (recovery slot)"
sync
reboot
