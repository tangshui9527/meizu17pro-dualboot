#!/system/bin/sh
# Flyme -> mainline Linux switch. Run as root from Flyme:
#   su -c "sh /vendor/custom/to-linux.sh"
# Writes mainline boot+dtbo images from the custom partition, verifies
# readback, then reboots. NEVER run from initramfs.
set -e

BOOT=/dev/block/by-name/boot
DTBO=/dev/block/by-name/dtbo
IMG_BOOT=/vendor/custom/mainline-boot.img
IMG_DTBO=/vendor/custom/mainline-dtbo.img

for f in "$IMG_BOOT" "$IMG_DTBO"; do
    [ -s "$f" ] || { echo "missing $f"; exit 1; }
done

echo "writing mainline boot..."
dd if="$IMG_BOOT" of="$BOOT" bs=4194304 conv=fsync || exit 1
echo "writing mainline dtbo..."
dd if="$IMG_DTBO" of="$DTBO" bs=4194304 conv=fsync || exit 1
sync

echo "verifying readback..."
sum_src=$(sha256sum "$IMG_BOOT" | cut -d' ' -f1)
sum_dst=$(dd if="$BOOT" bs=4194304 count=$(expr $(stat -c%s "$IMG_BOOT") / 4194304 + 1) 2>/dev/null | head -c $(stat -c%s "$IMG_BOOT") | sha256sum | cut -d' ' -f1)
if [ "$sum_src" != "$sum_dst" ]; then
    echo "FATAL: boot readback mismatch, NOT rebooting"
    exit 1
fi
echo "boot image verified OK; rebooting into mainline Linux"
sync
reboot
