#!/bin/sh
# Debian -> Flyme switch. Run as root from the mainline Debian system:
#   sh /mnt/custom/flyme/to-flyme.sh
# Writes stock Flyme boot+dtbo images from the custom partition, verifies
# readback, then reboots. NEVER run from initramfs.
set -e

BOOT=/dev/disk/by-partlabel/boot
DTBO=/dev/disk/by-partlabel/dtbo
IMG_BOOT=/mnt/custom/flyme/stock-boot.img
IMG_DTBO=/mnt/custom/flyme/stock-dtbo.img

for f in "$IMG_BOOT" "$IMG_DTBO"; do
    [ -s "$f" ] || { echo "missing $f"; exit 1; }
done

echo "writing stock Flyme boot..."
dd if="$IMG_BOOT" of="$BOOT" bs=4M conv=fsync || exit 1
echo "writing stock Flyme dtbo..."
dd if="$IMG_DTBO" of="$DTBO" bs=4M conv=fsync || exit 1
sync

echo "verifying readback..."
sz=$(stat -c%s "$IMG_BOOT")
sum_src=$(sha256sum "$IMG_BOOT" | cut -d' ' -f1)
sum_dst=$(dd if="$BOOT" bs=1M count=$((sz / 1048576 + 1)) 2>/dev/null | head -c "$sz" | sha256sum | cut -d' ' -f1)
if [ "$sum_src" != "$sum_dst" ]; then
    echo "FATAL: boot readback mismatch, NOT rebooting"
    exit 1
fi
echo "boot image verified OK; rebooting into Flyme"
sync
reboot
