#!/bin/sh
# Keep Android BCB pointed at the recovery slot (= Debian).
# Safe/idempotent: only writes misc first 32 bytes when command is not already
# "boot-recovery"; never touches userdata or system partitions.
set -e

MISC=""
i=0
while [ "$i" -lt 30 ]; do
    for p in /dev/disk/by-partlabel/misc /dev/block/by-name/misc; do
        if [ -e "$p" ]; then
            MISC="$p"
            break 2
        fi
    done
    i=$((i+1))
    sleep 0.5
done
[ -n "$MISC" ] || { echo "missing misc partition after 15s"; exit 1; }

cur=$(dd if="$MISC" bs=32 count=1 2>/dev/null | od -An -tx1 | tr -d ' \n')
case "$cur" in
    626f6f742d7265636f7665727900000000000000000000000000000000000000)
        echo "BCB already boot-recovery"
        exit 0
        ;;
esac

echo "setting BCB boot-recovery in $MISC"
dd if=/dev/zero of="$MISC" bs=32 count=1 conv=fsync 2>/dev/null
printf 'boot-recovery' | dd of="$MISC" bs=1 conv=fsync 2>/dev/null
sync
hex=$(dd if="$MISC" bs=13 count=1 2>/dev/null | od -An -tx1 | tr -d ' \n')
if [ "$hex" != "626f6f742d7265636f76657279" ]; then
    echo "FATAL: BCB verify failed ($hex)" >&2
    exit 1
fi
echo "BCB boot-recovery OK"
