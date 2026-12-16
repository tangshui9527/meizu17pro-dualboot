#!/bin/sh
# Flyme -> mainline Linux switch. Run as root from Flyme:
#   su -c "sh /cache/to-linux.sh"
# Writes mainline boot+dtbo images from the cache partition, verifies
# readback, then reboots. NEVER run from initramfs.
set -e

BOOT=/dev/block/by-name/boot
DTBO=/dev/block/by-name/dtbo

CACHEBASE=""
for C in /cache /tmp/cache /mnt/cache; do
    if [ -f "$C/mainline-boot.img" ] && [ -f "$C/mainline-dtbo.img" ]; then
        CACHEBASE="$C"; break
    fi
done
[ -n "$CACHEBASE" ] || { echo "cannot locate mainline images"; exit 1; }
IMG_BOOT="$CACHEBASE/mainline-boot.img"
IMG_DTBO="$CACHEBASE/mainline-dtbo.img"

echo "using images from $CACHEBASE"
echo "writing mainline boot..."
dd if="$IMG_BOOT" of="$BOOT" bs=4194304 conv=fsync || exit 1
echo "writing mainline dtbo..."
dd if="$IMG_DTBO" of="$DTBO" bs=4194304 conv=fsync || exit 1
sync

echo "verifying readback..."
sz=$(stat -Lc%s "$IMG_BOOT")
sum_src=$(sha256sum "$IMG_BOOT" | cut -d' ' -f1)
sum_dst=$(dd if="$BOOT" bs=4194304 count=$((sz / 4194304 + 1)) 2>/dev/null | head -c "$sz" | sha256sum | cut -d' ' -f1)
if [ "$sum_src" != "$sum_dst" ]; then
    echo "FATAL: boot readback mismatch, NOT rebooting"
    exit 1
fi
echo "boot image verified OK; rebooting into mainline Linux"
sync
reboot
