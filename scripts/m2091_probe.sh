#!/system/bin/sh
# Meizu 17 Pro (m2091 / SM8250) read-only pre-flight probe.
#
# Safety contract:
#   - This script only READS kernel/sysfs/proc/dev/block metadata.
#   - It never opens a partition for writing and never calls reboot/setprop/flash.
#   - Output goes to stdout only; the caller decides where to save it.
#
# Intended use (host):
#   adb push scripts/m2091_probe.sh /data/local/tmp/m2091_probe.sh
#   adb shell "su -c 'sh /data/local/tmp/m2091_probe.sh'" > m2091-probe.txt 2>&1
# or non-root (some sections will be less complete):
#   adb shell sh /data/local/tmp/m2091_probe.sh > m2091-probe.txt 2>&1

LC_ALL=C
export LC_ALL

section() {
    printf '\n\n==================== %s ====================\n' "$1"
}

sub() {
    printf '\n--- %s ---\n' "$1"
}

command_exists() {
    command -v "$1" >/dev/null 2>&1
}

prop() {
    getprop "$1" 2>/dev/null | tr -d '\r'
}

read_text() {
    [ -r "$1" ] || return 1
    tr -d '\r' < "$1" 2>/dev/null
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

# Resolve a /dev/block/by-name or /dev/block/mapper symlink to bytes via sysfs.
part_bytes_from_path() {
    p_path=$1
    p_target=$(readlink "$p_path" 2>/dev/null)
    [ -n "$p_target" ] || return 1
    p_base=${p_target##*/}
    p_sectors=$(tr -d '\r\n' < "/sys/class/block/$p_base/size" 2>/dev/null)
    case "$p_sectors" in
        ''|*[!0-9]*) return 1 ;;
    esac
    # awk uses floating point (exact up to 2^53), avoiding Android mksh 32-bit arithmetic overflow
    p_bytes=$(awk -v s="$p_sectors" 'BEGIN { printf "%.0f\n", s * 512 }')
    printf '%s\n' "$p_bytes"
}

# Print size in bytes for a partition found in by-name first, then mapper.
part_size_by_name() {
    ps_name=$1
    for ps_dir in /dev/block/by-name /dev/block/mapper; do
        if [ -e "$ps_dir/$ps_name" ] || [ -L "$ps_dir/$ps_name" ]; then
            ps_bytes=$(part_bytes_from_path "$ps_dir/$ps_name" 2>/dev/null) || return 1
            printf '%s\n' "$ps_bytes"
            return 0
        fi
    done
    return 1
}

section "0. PROBE METADATA"
printf 'probe_version=1 (read-only)\n'
printf 'timestamp=%s\n' "$(date 2>/dev/null || echo unknown)"
printf 'uname=%s\n' "$(uname -a 2>/dev/null || echo unknown)"
printf 'shell_id=%s\n' "$(id 2>/dev/null || echo unknown)"
probe_uid=$(id -u 2>/dev/null || echo unknown)
if [ "$probe_uid" != "0" ]; then
    printf '[WARN] Not uid=0. Some by-name/dmesg/device-tree reads may be denied. Re-run via adb root or su if needed.\n'
fi

section "1. PRODUCT / BOOT STATE PROPERTIES"
for prop_name in \
    ro.product.device \
    ro.product.model \
    ro.product.name \
    ro.product.brand \
    ro.board.platform \
    ro.boot.hardware \
    ro.boot.hardware.platform \
    ro.boot.hardware.sku \
    ro.boot.dynamic_partitions \
    ro.boot.super_partition \
    ro.boot.verifiedbootstate \
    ro.boot.flash.locked \
    ro.boot.vbmeta.device_state \
    ro.boot.slot_suffix \
    ro.boot.slot \
    ro.build.version.release \
    ro.build.display.id \
    ro.build.fingerprint
do
    printf '%-32s = %s\n' "$prop_name" "$(prop "$prop_name")"
done

section "2. ACTIVE SLOT"
slot_suffix=$(prop ro.boot.slot_suffix)
slot_short=$(prop ro.boot.slot)
if [ -z "$slot_suffix" ]; then
    case "$slot_short" in
        _a|_b) slot_suffix=$slot_short ;;
        a|b) slot_suffix="_$slot_short" ;;
    esac
fi
if [ -z "$slot_suffix" ]; then
    slot_suffix=$(tr ' ' '\n' < /proc/cmdline 2>/dev/null | sed -n 's/^androidboot.slot_suffix=//p' | head -n 1)
    case "$slot_suffix" in
        a|b) slot_suffix="_$slot_suffix" ;;
    esac
fi

case "$slot_suffix" in
    _a|a)
        slot_label=a
        inactive_label=b
        ;;
    _b|b)
        slot_label=b
        inactive_label=a
        ;;
    *)
        slot_label=unknown
        inactive_label=unknown
        ;;
esac

printf 'ro.boot.slot_suffix=%s\n' "$(prop ro.boot.slot_suffix)"
printf 'ro.boot.slot=%s\n' "$(prop ro.boot.slot)"
printf 'resolved_current_slot=%s\n' "${slot_label:-unknown}"
printf 'resolved_inactive_slot=%s\n' "${inactive_label:-unknown}"

section "3. KERNEL COMMAND LINE"
printf '/proc/cmdline:\n'
cat /proc/cmdline 2>/dev/null || echo '(unreadable)'
printf '\n'

section "4. COMPLETE /dev/block/by-name MAP + SIZES"
printf '%-32s %-26s %14s %12s\n' "NAME" "SYMLINK_TARGET" "BYTES" "HUMAN"
printf '%-32s %-26s %14s %12s\n' "--------------------------------" "--------------------------" "--------------" "------------"
for part in /dev/block/by-name/*; do
    [ -e "$part" ] || [ -L "$part" ] || continue
    part_name=${part##*/}
    part_target=$(readlink "$part" 2>/dev/null)
    [ -n "$part_target" ] || part_target='?'
    part_bytes=$(part_bytes_from_path "$part" 2>/dev/null || true)
    printf '%-32s %-26s %14s %12s\n' "$part_name" "$part_target" "${part_bytes:-?}" "$(human_bytes "$part_bytes")"
done

sub "/dev/block/mapper (dynamic logical partitions, if any)"
mapper_found=0
for part in /dev/block/mapper/*; do
    [ -b "$part" ] || continue
    mapper_found=1
    part_name=${part##*/}
    part_target=$(readlink "$part" 2>/dev/null)
    [ -n "$part_target" ] || part_target='?'
    part_bytes=$(part_bytes_from_path "$part" 2>/dev/null || true)
    printf '%-32s %-26s %14s %12s\n' "$part_name" "$part_target" "${part_bytes:-?}" "$(human_bytes "$part_bytes")"
done
[ "$mapper_found" -eq 1 ] || printf '(no accessible logical block devices in /dev/block/mapper)\n'

sub "/proc/partitions (raw kernel block list)"
cat /proc/partitions 2>/dev/null || echo '(unreadable)'

sub "Boot / slot / recovery / storage candidates (metadata only; NO content is read)"
printf '%-18s %14s %12s\n' "NAME" "BYTES" "HUMAN"
for cand in boot boot_a boot_b recovery recovery_a recovery_b vendor_boot_a vendor_boot_b init_boot_a init_boot_b dtbo dtbo_a dtbo_b vbmeta vbmeta_a vbmeta_b vbmeta_system vbmeta_system_a vbmeta_system_b misc cache system system_a system_b vendor vendor_a vendor_b product product_a product_b super custom vm-system vm-linux userdata; do
    cand_bytes=$(part_size_by_name "$cand" 2>/dev/null || true)
    if [ -n "$cand_bytes" ]; then
        printf '%-18s %14s %12s\n' "$cand" "$cand_bytes" "$(human_bytes "$cand_bytes")"
    else
        printf '%-18s %14s %12s\n' "$cand" "-" "absent/not-mapped"
    fi
done

sub "Mounted filesystems and free space (df -k, filtered)"
if command_exists df; then
    df -k 2>/dev/null | awk 'NR == 1 || /(\/data$|\/cache$|system|vendor|product)/' | head -n 80
else
    printf '(df not available)\n'
fi

section "5. DISPLAY / DSI PANEL / TOUCHSCREEN"
sub "Framebuffer sysfs"
for fb_file in /sys/class/graphics/fb0/name /sys/class/graphics/fb0/modes /sys/class/graphics/fb0/virtual_size; do
    if [ -r "$fb_file" ]; then
        printf '%s = %s\n' "$fb_file" "$(read_text "$fb_file" | head -n 5 | tr '\n' ' ')"
    fi
done

sub "DRM connectors"
drm_found=0
for connector in /sys/class/drm/card*-*; do
    [ -d "$connector" ] || continue
    drm_found=1
    c_status=$(tr -d '\r\n' < "$connector/status" 2>/dev/null)
    c_enabled=$(tr -d '\r\n' < "$connector/enabled" 2>/dev/null)
    c_modes=$(tr '\n' ' ' < "$connector/modes" 2>/dev/null | head -c 300)
    c_driver=$(readlink "$connector/device/driver" 2>/dev/null)
    c_driver=${c_driver##*/}
    printf '%s: status=%s enabled=%s driver=%s modes=%s\n' "${connector##*/}" "${c_status:-?}" "${c_enabled:-?}" "${c_driver:-?}" "${c_modes:-?}"
done
[ "$drm_found" -eq 1 ] || printf '(no DRM connector entries)\n'

sub "Device-tree panel / DSI / touch properties"
if [ -d /sys/firmware/devicetree/base ]; then
    DT_ROOT=/sys/firmware/devicetree/base
elif [ -d /proc/device-tree ]; then
    DT_ROOT=/proc/device-tree
else
    DT_ROOT=""
fi
if [ -n "$DT_ROOT" ]; then
    printf 'dt_root=%s\n' "$DT_ROOT"
    find "$DT_ROOT" -maxdepth 8 -type f \( \
        -name 'qcom,mdss-dsi-panel-name' -o \
        -name 'qcom,mdss-dsi-panel-type' -o \
        -name 'qcom,mdss-dsi-panel-framerate' -o \
        -name 'qcom,mdss-dsi-panel-width' -o \
        -name 'qcom,mdss-dsi-panel-height' -o \
        -name 'qcom,mdss-dsi-panel-controller' \
    \) 2>/dev/null | head -n 80 | while IFS= read -r dt_file; do
        case "$dt_file" in
            *panel-name*|*panel-type*|*panel-framerate*|*panel-controller*)
                dt_value=$(tr '\0' ' ' < "$dt_file" 2>/dev/null | head -c 300)
                ;;
            *)
                dt_value=$(od -An -tx1 "$dt_file" 2>/dev/null | tr -d '\n' | head -c 120)
                ;;
        esac
        printf '%s = %s\n' "$dt_file" "$dt_value"
    done

    sub "Device-tree compatible strings matching display/touch keywords"
    find "$DT_ROOT" -maxdepth 7 -type f -name compatible 2>/dev/null | while IFS= read -r dt_file; do
        dt_value=$(tr '\0' '|' < "$dt_file" 2>/dev/null)
        case "$dt_value" in
            *dsi*|*panel*|*goodix*|*focaltech*|*synaptics*|*novatek*|*himax*|*touch*|*ts*)
                printf '%s = %s\n' "$dt_file" "$dt_value"
                ;;
        esac
    done | head -n 120
else
    printf '(/sys/firmware/devicetree/base and /proc/device-tree not available)\n'
fi

sub "Display / panel related dmesg"
if dmesg >/dev/null 2>&1; then
    dmesg 2>/dev/null | grep -iE 'dsi|panel|primary display|msm_drm|mdss|goodix|focaltech|synaptics|novatek|himax|silead|touch' | tail -n 180
else
    printf '(dmesg is not readable without root or is restricted)\n'
fi

sub "dumpsys display (filtered)"
if command_exists dumpsys; then
    dumpsys display 2>/dev/null | grep -iE 'DisplayDeviceInfo|mDisplayId|uniqueId|panel|dsi|real [0-9]+ x|fps' | head -n 100
else
    printf '(dumpsys not available)\n'
fi

sub "/proc/bus/input/devices"
head -n 500 /proc/bus/input/devices 2>/dev/null || echo '(unreadable)'

sub "/sys/class/input summary"
for input_dir in /sys/class/input/input*; do
    [ -d "$input_dir" ] || continue
    in_name=$(tr -d '\r\n' < "$input_dir/name" 2>/dev/null)
    in_phys=$(tr -d '\r\n' < "$input_dir/phys" 2>/dev/null)
    in_driver=$(readlink "$input_dir/device/driver" 2>/dev/null)
    in_driver=${in_driver##*/}
    printf '%s name="%s" phys="%s" driver="%s"\n' "${input_dir##*/}" "$in_name" "$in_phys" "${in_driver:-?}"
done

sub "I2C / SPI device + driver bindings (touch controllers usually appear here)"
for bus_dev in /sys/bus/i2c/devices/* /sys/bus/spi/devices/*; do
    [ -e "$bus_dev" ] || continue
    b_name=""
    if [ -r "$bus_dev/name" ]; then
        b_name=$(tr -d '\r\n' < "$bus_dev/name" 2>/dev/null)
    fi
    b_driver=$(readlink "$bus_dev/driver" 2>/dev/null)
    b_driver=${b_driver##*/}
    printf '%s name="%s" driver="%s"\n' "${bus_dev##*/}" "$b_name" "${b_driver:-none}"
done

sub "getevent -pl (input capabilities)"
if command_exists getevent; then
    if command_exists timeout; then
        timeout 8 getevent -pl 2>&1 | head -n 500
    else
        getevent -pl 2>&1 | head -n 500
    fi
else
    printf '(getevent not available)\n'
fi

section "6. SUMMARY"
printf 'current_slot=%s\n' "${slot_label:-unknown}"
printf 'inactive_slot=%s\n' "${inactive_label:-unknown}"
printf 'current_slot_suffix=%s\n' "${slot_suffix:-unknown}"

has_dedicated_recovery=0
for rec_name in recovery recovery_a recovery_b; do
    if part_size_by_name "$rec_name" >/dev/null 2>&1; then
        has_dedicated_recovery=1
        rec_bytes=$(part_size_by_name "$rec_name" 2>/dev/null)
        printf '%s=present (%s bytes)\n' "$rec_name" "$rec_bytes"
    else
        printf '%s=absent\n' "$rec_name"
    fi
done

has_ab_boot=0
if part_size_by_name boot_a >/dev/null 2>&1 && part_size_by_name boot_b >/dev/null 2>&1; then
    has_ab_boot=1
fi
has_single_boot=0
if part_size_by_name boot >/dev/null 2>&1; then
    has_single_boot=1
fi
printf 'has_boot_a_and_boot_b=%s\n' "$has_ab_boot"
printf 'has_single_boot=%s\n' "$has_single_boot"
if [ "$has_ab_boot" -eq 1 ]; then
    printf 'slot_layout=A/B\n'
elif [ "$has_single_boot" -eq 1 ]; then
    printf 'slot_layout=A-only (single boot; no _a/_b slot pair)\n'
else
    printf 'slot_layout=unknown\n'
fi

if [ "$has_dedicated_recovery" -eq 1 ]; then
    printf 'recovery_arch_hint=dedicated recovery partition found -> branch A candidate (mkbootimg into recovery + BCB cleanup in initramfs)\n'
elif [ "$has_ab_boot" -eq 1 ]; then
    printf 'recovery_arch_hint=no dedicated recovery found; A/B boot pair exists -> likely Recovery-as-Boot / ramdisk path (branch B candidate)\n'
elif [ "$has_single_boot" -eq 1 ]; then
    printf 'recovery_arch_hint=no dedicated recovery and no A/B pair; single boot only -> inspect boot ramdisk/init policy before choosing a path\n'
else
    printf 'recovery_arch_hint=unclear; inspect partition table above\n'
fi

printf '\nKey storage/rootfs candidates (sizes only):\n'
for key_name in cache custom vm-system vm-linux system_b vendor_b product_b system_a vendor_a product_a system vendor product userdata; do
    key_bytes=$(part_size_by_name "$key_name" 2>/dev/null || true)
    if [ -n "$key_bytes" ]; then
        printf '  %-12s present  %s bytes (%s)\n' "$key_name" "$key_bytes" "$(human_bytes "$key_bytes")"
    else
        printf '  %-12s absent/not-mapped\n' "$key_name"
    fi
done
printf '\nNOTE: userdata must NOT be formatted, resized, or used as a Linux rootfs store. Its size is shown only for boundary awareness.\n'
printf 'PROBE_COMPLETE=1 (read-only; no partition content was written)\n'