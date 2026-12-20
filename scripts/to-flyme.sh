#!/bin/sh
# Debian (recovery slot) -> Flyme (boot slot).
# Layout: boot = Flyme (normal), dtbo = stock, recovery = Debian (mainline + Debian initramfs).
# ABL boots the recovery slot when misc BCB says "boot-recovery" (Debian default),
# and boots the boot partition when the BCB command is empty (Flyme).
# Run as root in Debian; NEVER run from initramfs.
set -e

log() {
    echo "$*"
    logger -t to-flyme "$*" 2>/dev/null || true
}

[ "$(id -u)" -eq 0 ] || {
    echo "ERROR: must run as root (use Debian SSH root or 'su -'; sudo is not installed)."
    exit 1
}

MISC=/dev/disk/by-partlabel/misc
[ -b "$MISC" ] || { log "FATAL: missing $MISC"; exit 1; }

log "step 1/4: clearing BCB in $MISC (next boot -> boot partition = Flyme)..."
if ! dd if=/dev/zero of="$MISC" bs=32 count=1 conv=fsync; then
    log "FATAL: dd to $MISC failed"
    exit 1
fi
# conv=fsync already flushes the block device; avoid a global sync that can stall on other filesystems.
blockdev --flushbufs "$MISC" 2>/dev/null || true

log "step 2/4: verifying first 32 bytes are zero..."
hex=$(dd if="$MISC" bs=32 count=1 2>/dev/null | od -An -tx1 | tr -d ' \n')
case "$hex" in
    *[1-9a-f]*)
        log "FATAL: BCB clear verify failed ($hex), NOT rebooting"
        exit 1
        ;;
esac

log "step 3/4: BCB cleared OK; calling reboot into Flyme (boot slot)"
if reboot; then
    log "WARN: reboot returned 0 but system is still running"
else
    log "FATAL: reboot command failed rc=$?"
fi
exit 1
