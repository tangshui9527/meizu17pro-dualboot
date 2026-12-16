#!/bin/sh
# Debian -> Flyme switch. Run as root from the mainline Debian system:
#   sh /tmp/custom/flyme/to-flyme.sh
# Writes stock Flyme boot+dtbo images from the cache partition, verifies
# readback, then reboots. NEVER run from initramfs.
set -e

BOOT=/dev/disk/by-partlabel/boot
DTBO=/dev/disk/by-partlabel/dtbo

CACHEBASE=""
for C in /tmp/cache /cache /mnt/cache; do
    if [ -f "$C/stock-boot.img" ] && [ -f "$C/stock-dtbo.img" ]; then
        CACHEBASE="$C"; break
    fi
done
[ -n "$CACHEBASE" ] || { echo "cannot locate stock images (mount cache first: mount /dev/disk/by-partlabel/cache /tmp/cache)"; exit 1; }
IMG_BOOT="$CACHEBASE/stock-boot.img"
IMG_DTBO="$CACHEBASE/stock-dtbo.img"

echo "using images from $CACHEBASE"
echo "writing stock Flyme boot..."
dd if="$IMG_BOOT" of="$BOOT" bs=4M conv=fsync || exit 1
echo "writing stock Flyme dtbo..."
dd if="$IMG_DTBO" of="$DTBO" bs=4M conv=fsync || exit 1
sync

echo "verifying readback..."
sz=$(stat -Lc%s "$IMG_BOOT")
sum_src=$(sha256sum "$IMG_BOOT" | cut -d' ' -f1)
sum_dst=$(dd if="$BOOT" bs=1M count=$((sz / 1048576 + 1)) 2>/dev/null | head -c "$sz" | sha256sum | cut -d' ' -f1)
if [ "$sum_src" != "$sum_dst" ]; then
    echo "FATAL: boot readback mismatch, NOT rebooting"
    exit 1
fi
echo "boot image verified OK; rebooting into Flyme"
sync
reboot
