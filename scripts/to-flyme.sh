#!/bin/sh
# Debian (recovery slot) -> Flyme (boot slot).
# Layout: boot = Flyme (normal), dtbo = stock, recovery = Debian (mainline + Debian initramfs).
# ABL boots the recovery slot when misc BCB says "boot-recovery" (Debian default),
# and boots the boot partition when the BCB command is empty (Flyme).
# Run as root in Debian; NEVER run from initramfs.
set -e

MISC=/dev/disk/by-partlabel/misc
[ -b "$MISC" ] || { echo "missing $MISC"; exit 1; }

echo "clearing BCB in $MISC (next boot -> boot partition = Flyme)..."
dd if=/dev/zero of="$MISC" bs=32 count=1 conv=fsync
sync

hex=$(dd if="$MISC" bs=32 count=1 2>/dev/null | od -An -tx1 | tr -d ' \n')
case "$hex" in
    *[1-9a-f]*)
        echo "FATAL: BCB clear verify failed ($hex), NOT rebooting"
        exit 1
        ;;
esac
echo "BCB cleared OK; rebooting into Flyme"
sync
reboot
