#!/bin/sh
# Host-side lossless backup of the Meizu 17 Pro (m2091) boot chain.
#
# Runs on macOS or Linux with adb + root access on the phone (adbd uid 0 or su).
# The phone is only READ from /dev/block/by-name/<partition>; nothing is flashed,
# erased, mounted, or written on the device.
#
# Usage:
#   sh scripts/backup_m2091.sh [OUTPUT_DIR]
# Default output:
#   <repo>/backups/m2091-YYYYMMDD-HHMMSS/
# Optional env:
#   M2091_BACKUP_ROOT=/path/to/backups
#   M2091_ALLOW_ANY_DEVICE=1   (skip the m2091 product-name guard)

set -eu

SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
REPO_DIR=$(CDPATH='' cd -- "$SCRIPT_DIR/.." && pwd)
BACKUP_ROOT=${M2091_BACKUP_ROOT:-"$REPO_DIR/backups"}
STAMP=$(date +%Y%m%d-%H%M%S)
OUT=${1:-"$BACKUP_ROOT/m2091-$STAMP"}

# Supports both A-only (m2091: single boot/dtbo/vbmeta/recovery) and A/B layouts.
# Explicitly excludes userdata, super, metadata.
CANDIDATES="boot boot_a boot_b vendor_boot_a vendor_boot_b init_boot_a init_boot_b dtbo dtbo_a dtbo_b vbmeta vbmeta_a vbmeta_b vbmeta_system vbmeta_system_a vbmeta_system_b misc recovery recovery_a recovery_b persist"

die() {
    printf 'ERROR: %s\n' "$*" >&2
    exit 1
}

warn() {
    printf 'WARN: %s\n' "$*" >&2
}

human_bytes() {
    awk -v n="${1:-}" 'BEGIN {
        if (n == "" || n !~ /^[0-9]+$/) { print "?"; exit }
        if (n >= 1099511627776) printf "%.2f TiB", n / 1099511627776;
        else if (n >= 1073741824) printf "%.2f GiB", n / 1073741824;
        else if (n >= 1048576) printf "%.2f MiB", n / 1048576;
        else if (n >= 1024) printf "%.2f KiB", n / 1024;
        else printf "%d B", n;
    }'
}

sha256_host() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$1" | awk '{print $1}'
    elif command -v shasum >/dev/null 2>&1; then
        shasum -a 256 "$1" | awk '{print $1}'
    else
        die "No SHA-256 tool found on host (need sha256sum or shasum)"
    fi
}

command -v adb >/dev/null 2>&1 || die "adb not found in PATH"

# --- Host/device guards ------------------------------------------------------
adb_state=$(adb get-state 2>/dev/null | tr -d '\r\n' || true)
[ "$adb_state" = "device" ] || die "No single adb device in 'device' state (got: ${adb_state:-none}). Check 'adb devices -l'."

# --- Forbidden partition assertion ------------------------------------------
for p in $CANDIDATES; do
    case "$p" in
        userdata|userdata_*|super|metadata|metadata_*)
            die "Refusing forbidden partition in candidate list: $p"
            ;;
    esac
done

product=$(adb shell getprop ro.product.device 2>/dev/null | tr -d '\r\n')
model=$(adb shell getprop ro.product.model 2>/dev/null | tr -d '\r\n')
android_release=$(adb shell getprop ro.build.version.release 2>/dev/null | tr -d '\r\n')
case "$product:$model" in
    *m2091*|*M2091*|*17\ Pro*|*17Pro*|*M091Q*|*M091M*)
        ;;
    *)
        if [ "${M2091_ALLOW_ANY_DEVICE:-0}" != "1" ]; then
            die "This does not look like a Meizu 17 Pro (ro.product.device='$product', ro.product.model='$model'). Set M2091_ALLOW_ANY_DEVICE=1 to override."
        fi
        warn "Product guard bypassed for device='$product' model='$model'"
        ;;
esac
printf 'Device: product=%s model=%s Android=%s\n' "$product" "$model" "$android_release"

# --- Root access: adbd uid 0 preferred, otherwise su -c ----------------------
host_uid=$(adb shell id -u 2>/dev/null | tr -d '\r\n' | tail -n 1 || true)
if [ "$host_uid" = "0" ]; then
    ROOT_MODE=direct
else
    su_uid=$(adb shell "su -c 'id -u'" 2>/dev/null | tr -d '\r\n' | tail -n 1 || true)
    if [ "$su_uid" = "0" ]; then
        ROOT_MODE=su
    else
        die "Root access required. Use 'adb root' (if supported) or grant su to shell, then retry."
    fi
fi
printf 'Root mode: %s\n' "$ROOT_MODE"

run_root() {
    # $1 must not contain single quotes. Redirect stdin so adb cannot consume the caller's loop input.
    if [ "$ROOT_MODE" = "direct" ]; then
        adb shell "$1" < /dev/null
    else
        adb shell "su -c '$1'" < /dev/null
    fi
}

stream_root() {
    # Stream raw bytes from the device to stdout; $1 must not contain single quotes.
    # stdin is /dev/null so adb exec-out cannot eat the partition-list file used by the loop.
    if [ "$ROOT_MODE" = "direct" ]; then
        adb exec-out "$1" < /dev/null
    else
        adb exec-out "su -c '$1'" < /dev/null
    fi
}

# --- Enumerate partitions and sizes -----------------------------------------
part_list=$(run_root "ls -1 /dev/block/by-name" 2>/dev/null | tr -d '\r' || true)
[ -n "$part_list" ] || die "Cannot list /dev/block/by-name; root or SELinux policy is blocking access."

get_part_bytes() {
    gp_name=$1
    gp_target=$(run_root "readlink /dev/block/by-name/$gp_name" 2>/dev/null | tr -d '\r\n')
    gp_base=${gp_target##*/}
    case "$gp_base" in
        ''|*[!A-Za-z0-9._-]*)
            die "Unexpected block target for $gp_name: '$gp_target'"
            ;;
    esac
    gp_sectors=$(run_root "cat /sys/class/block/$gp_base/size" 2>/dev/null | tr -d '\r\n')
    case "$gp_sectors" in
        ''|*[!0-9]*)
            die "Cannot determine size for $gp_name (sysfs /sys/class/block/$gp_base/size)"
            ;;
    esac
    printf '%s\n' $((gp_sectors * 512))
}

TAB=$(printf '\t')
TMP=$(mktemp "${TMPDIR:-/tmp}/m2091-parts.XXXXXX")
cleanup() {
    rm -f "$TMP"
}
trap cleanup EXIT HUP INT TERM

TOTAL_BYTES=0
PRESENT_COUNT=0
for p in $CANDIDATES; do
    if printf '%s\n' "$part_list" | grep -qx "$p"; then
        sz=$(get_part_bytes "$p")
        [ "$sz" -gt 0 ] || die "Partition $p reports zero size; refusing to continue."
        printf '%s\t%s\n' "$p" "$sz" >> "$TMP"
        TOTAL_BYTES=$((TOTAL_BYTES + sz))
        PRESENT_COUNT=$((PRESENT_COUNT + 1))
    fi
done
[ "$PRESENT_COUNT" -gt 0 ] || die "None of the expected boot-chain partitions were found. Aborting."

# --- Output directory + free-space check ------------------------------------
if [ -e "$OUT" ]; then
    if [ -d "$OUT" ] && [ -z "$(ls -A "$OUT" 2>/dev/null)" ]; then
        :
    else
        die "Output path already exists and is not empty: $OUT"
    fi
fi
OUT_PARENT=$(dirname -- "$OUT")
mkdir -p "$OUT_PARENT"
avail_kb=$(df -k "$OUT_PARENT" | awk 'NR == 2 {print $4}')
need_kb=$(( (TOTAL_BYTES + 1023) / 1024 + 32768 ))
if [ "${avail_kb:-0}" -lt "$need_kb" ]; then
    die "Not enough free space in $OUT_PARENT: need ~${need_kb} KiB, available ${avail_kb:-?} KiB"
fi
mkdir -p "$OUT"
printf 'Backup directory: %s\n' "$OUT"
printf 'Partitions to read: %s (%s bytes / %s)\n' "$PRESENT_COUNT" "$TOTAL_BYTES" "$(human_bytes "$TOTAL_BYTES")"

slot=$(adb shell getprop ro.boot.slot_suffix 2>/dev/null | tr -d '\r\n')
{
    printf 'backup_time_utc=%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    printf 'product_device=%s\n' "$product"
    printf 'product_model=%s\n' "$model"
    printf 'android_release=%s\n' "$android_release"
    printf 'active_slot_suffix=%s\n' "${slot:-unknown}"
    printf 'root_mode=%s\n' "$ROOT_MODE"
    printf 'adbd_version=%s\n' "$(adb version 2>/dev/null | head -n 1)"
    printf 'backup_method=adb exec-out + dd (device partitions are read-only)\n'
} > "$OUT/device-info.txt"

: > "$OUT/SHA256SUMS"
{
    printf 'partition\tbytes\tdevice_node\n'
} > "$OUT/partition-sizes.tsv"

# --- Stream each partition, verify size + SHA-256 against the device --------
while IFS="$TAB" read -r p expected <&3; do
    dev="/dev/block/by-name/$p"
    img_part="$OUT/$p.img.part"
    img="$OUT/$p.img"
    printf '==> %-24s %s bytes (%s)\n' "$p" "$expected" "$(human_bytes "$expected")"

    if ! stream_root "dd if=$dev bs=4194304 2>/dev/null" > "$img_part"; then
        rm -f "$img_part"
        die "dd stream failed for $p (completed partitions remain valid in $OUT)"
    fi

    actual=$(wc -c < "$img_part" | tr -d ' ')
    if [ "$actual" -ne "$expected" ]; then
        rm -f "$img_part"
        die "Size mismatch for $p: expected $expected, got $actual"
    fi

    host_sha=$(sha256_host "$img_part")
    dev_sha=$(run_root "sha256sum $dev" 2>/dev/null | awk '{print $1}' | tr -d '\r\n')
    if [ -z "$dev_sha" ] || [ "$host_sha" != "$dev_sha" ]; then
        rm -f "$img_part"
        die "SHA-256 mismatch for $p (host=$host_sha device=${dev_sha:-unreadable})"
    fi

    mv "$img_part" "$img"
    printf '%s  %s.img\n' "$host_sha" "$p" >> "$OUT/SHA256SUMS"
    printf '%s\t%s\t%s\n' "$p" "$expected" "$dev" >> "$OUT/partition-sizes.tsv"
done 3< "$TMP"

printf '\nBackup complete. Files:\n'
ls -lh "$OUT"
printf '\nHost-side checksum file: %s/SHA256SUMS\n' "$OUT"
printf 'Verify on macOS/Linux with:\n  (cd "%s" && shasum -a 256 -c SHA256SUMS)\n' "$OUT"
printf 'Keep this backup offline before any fastboot/boot-image work.\n'