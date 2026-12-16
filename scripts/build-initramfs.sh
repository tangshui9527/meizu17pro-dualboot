#!/bin/sh
# Build the m2091 initramfs (BusyBox static, AArch64) for the reverse-jumper router.
#
# What the generated /init does, in order:
#   1. Mount devtmpfs/proc/sysfs/configfs and locate the custom partition read-only.
#   2. Check for the one-shot flag /mnt/custom/boot-mainline.flag; otherwise poll
#      /dev/input/event* for KEY_VOLUMEUP held down during a 1.5 s window.
#   3. Flag present or Vol+: delete the flag, bring up the USB gadget, mount
#      /mnt/custom/linux-rootfs.img through a loop device and switch_root into Debian.
#   4. Otherwise (default): decompress flyme-kernel.gz into RAM, load the stock
#      Flyme kernel + Magisk ramdisk + DTB + cmdline through static kexec and kexec -e.
#   5. If any step fails, start the USB ECM/RNDIS + ACM telnet/serial emergency shell.
#
# Safety:
#   - Host-side script only writes under the output directory.
#   - Embedded /init never touches userdata/super/metadata/misc; its only possible
#     persistent write is deleting the one-shot flag file on the custom partition.
#
# Usage:
#   sh scripts/build-initramfs.sh
#
# Optional env:
#   BUSYBOX_BIN=/path/to/static-aarch64-busybox   use an existing static binary
#   BUSYBOX_SRC=/path/to/busybox-source            compile this source tree
#   BUSYBOX_VERSION=1.36.1                         source tarball version to download
#   CROSS_COMPILE=aarch64-linux-gnu-               cross toolchain prefix
#   KEXEC_BIN=/path/to/static-aarch64-kexec        static kexec (or out/kexec-aarch64-static)
#   KEYCHECK_BIN=/path/to/m2091-keycheck           static Vol+ helper (or out/m2091-keycheck-aarch64-static)
#   M2091_OUT_DIR=/path/to/out                     default <repo>/out
#   INITRAMFS_OUT=/path/to/initramfs.cpio.gz       default <out>/initramfs.cpio.gz
#   USB_NET_MODE=auto|ecm|rndis                     default auto (ECM, then RNDIS)
#   M2091_INITRAMFS_MODULES_DIR=/path/to/lib/modules  optional .ko tree to include

set -eu

SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
REPO_DIR=$(CDPATH='' cd -- "$SCRIPT_DIR/.." && pwd)
OUT_DIR=${M2091_OUT_DIR:-"$REPO_DIR/out"}
mkdir -p "$OUT_DIR"
OUT_DIR=$(CDPATH='' cd -- "$OUT_DIR" && pwd)
INITRAMFS_OUT=${INITRAMFS_OUT:-"$OUT_DIR/initramfs.cpio.gz"}
STAGE_DIR="$OUT_DIR/initramfs-root"
CACHE_DIR="$OUT_DIR/.cache/initramfs"
BUSYBOX_VERSION=${BUSYBOX_VERSION:-1.36.1}
CROSS_COMPILE=${CROSS_COMPILE:-aarch64-linux-gnu-}
USB_NET_MODE=${USB_NET_MODE:-auto}
BUSYBOX_BIN=${BUSYBOX_BIN:-}
BUSYBOX_SRC=${BUSYBOX_SRC:-}
MODULES_DIR=${M2091_INITRAMFS_MODULES_DIR:-}
KEXEC_BIN=${KEXEC_BIN:-}
KEYCHECK_BIN=${KEYCHECK_BIN:-}

die() {
    printf 'ERROR: %s\n' "$*" >&2
    exit 1
}

warn() {
    printf 'WARN: %s\n' "$*" >&2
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

is_aarch64_elf() {
    f_bin=$1
    [ -f "$f_bin" ] && [ -s "$f_bin" ] || return 1
    f_magic=$(dd if="$f_bin" bs=1 count=4 2>/dev/null | od -An -tx1 | tr -d ' \n')
    [ "$f_magic" = "7f454c46" ] || return 1
    f_machine=$(dd if="$f_bin" bs=1 skip=18 count=2 2>/dev/null | od -An -tx1 | tr -d ' \n')
    [ "$f_machine" = "b700" ] || return 1
    return 0
}

verify_static_arm64() {
    v_label=$1
    v_bin=$2
    [ -f "$v_bin" ] && [ -s "$v_bin" ] || die "$v_label does not exist or is empty: $v_bin"
    is_aarch64_elf "$v_bin" || die "$v_label is not an AArch64 ELF: $v_bin"
    if command -v file >/dev/null 2>&1; then
        if ! file "$v_bin" | grep -Eq 'statically linked|static-pie'; then
            die "$v_label is not statically linked (initramfs has no libc): $(file "$v_bin")"
        fi
    else
        warn "Host has no 'file' command; cannot verify $v_label is statically linked"
    fi
}

verify_busybox() {
    verify_static_arm64 BusyBox "$1"
}

set_busybox_cfg() {
    cfg_key=$1
    cfg_val=$2
    cfg_file=$3
    grep -v -e "^${cfg_key}=" -e "^# ${cfg_key} is not set$" "$cfg_file" > "${cfg_file}.new" 2>/dev/null || true
    printf '%s=%s\n' "$cfg_key" "$cfg_val" >> "${cfg_file}.new"
    mv "${cfg_file}.new" "$cfg_file"
}

build_busybox() {
    if [ -n "$BUSYBOX_BIN" ]; then
        [ -f "$BUSYBOX_BIN" ] || die "BUSYBOX_BIN does not exist: $BUSYBOX_BIN"
        verify_busybox "$BUSYBOX_BIN"
        printf 'Using prebuilt BusyBox: %s\n' "$BUSYBOX_BIN" >&2
        return 0
    fi

    if [ -n "$BUSYBOX_SRC" ]; then
        [ -d "$BUSYBOX_SRC" ] || die "BUSYBOX_SRC is not a directory: $BUSYBOX_SRC"
        bb_src=$BUSYBOX_SRC
    else
        mkdir -p "$CACHE_DIR"
        bb_tar="$CACHE_DIR/busybox-$BUSYBOX_VERSION.tar.bz2"
        bb_src="$CACHE_DIR/busybox-$BUSYBOX_VERSION"
        if [ ! -f "$bb_tar" ]; then
            command -v curl >/dev/null 2>&1 || command -v wget >/dev/null 2>&1 || \
                die "Need curl or wget to download BusyBox source"
            url="https://busybox.net/downloads/busybox-$BUSYBOX_VERSION.tar.bz2"
            printf 'Downloading %s\n' "$url" >&2
            if command -v curl >/dev/null 2>&1; then
                curl -fL --retry 3 "$url" -o "$bb_tar"
            else
                wget -O "$bb_tar" "$url"
            fi
        fi
        if [ ! -d "$bb_src" ]; then
            tar -xjf "$bb_tar" -C "$CACHE_DIR"
        fi
    fi

    bb_cc="${CROSS_COMPILE}gcc"
    command -v "$bb_cc" >/dev/null 2>&1 || die "Cross compiler '$bb_cc' not found. Install gcc-aarch64-linux-gnu, run on an AArch64 Linux host, or pass BUSYBOX_BIN=/path/to/static-aarch64-busybox."

    printf 'Compiling static AArch64 BusyBox from %s\n' "$bb_src" >&2
    (
        cd "$bb_src"
        make ARCH=arm64 CROSS_COMPILE="$CROSS_COMPILE" defconfig >/dev/null
        # Static, loop/switch_root, ConfigFS-friendly networking and emergency shell applets.
        set_busybox_cfg CONFIG_STATIC y .config
        set_busybox_cfg CONFIG_PIE n .config
        # BusyBox 1.36 tc uses CBQ netlink structs removed from newer kernel headers.
        set_busybox_cfg CONFIG_TC n .config
        set_busybox_cfg CONFIG_LOSETUP y .config
        set_busybox_cfg CONFIG_SWITCH_ROOT y .config
        set_busybox_cfg CONFIG_MOUNT y .config
        set_busybox_cfg CONFIG_FEATURE_MOUNT_LOOP y .config
        set_busybox_cfg CONFIG_FEATURE_MOUNT_FLAGS y .config
        set_busybox_cfg CONFIG_MDEV y .config
        set_busybox_cfg CONFIG_BLKID y .config
        set_busybox_cfg CONFIG_IP y .config
        set_busybox_cfg CONFIG_IFCONFIG y .config
        set_busybox_cfg CONFIG_TELNETD y .config
        set_busybox_cfg CONFIG_FEATURE_TELNETD_STANDALONE y .config
        set_busybox_cfg CONFIG_MODPROBE y .config
        set_busybox_cfg CONFIG_ASH y .config
        set_busybox_cfg CONFIG_SH_IS_ASH y .config
        set_busybox_cfg CONFIG_DD y .config
        set_busybox_cfg CONFIG_TR y .config
        set_busybox_cfg CONFIG_GREP y .config
        set_busybox_cfg CONFIG_CUT y .config
        set_busybox_cfg CONFIG_MKNOD y .config
        set_busybox_cfg CONFIG_SLEEP y .config
        set_busybox_cfg CONFIG_SYNC y .config
        set_busybox_cfg CONFIG_FIND y .config
        set_busybox_cfg CONFIG_HEAD y .config
        set_busybox_cfg CONFIG_SED y .config
        set_busybox_cfg CONFIG_AWK y .config
        set_busybox_cfg CONFIG_CTTYHACK y .config
        set_busybox_cfg CONFIG_REBOOT y .config
        set_busybox_cfg CONFIG_POWEROFF y .config
        # gunzip is used by /init to decompress flyme-kernel.gz into RAM before kexec.
        set_busybox_cfg CONFIG_GZIP y .config
        set_busybox_cfg CONFIG_GUNZIP y .config
        set_busybox_cfg CONFIG_ZCAT y .config
        yes '' | make ARCH=arm64 CROSS_COMPILE="$CROSS_COMPILE" oldconfig >/dev/null 2>&1 || true
        grep -q '^CONFIG_STATIC=y$' .config || die "BusyBox oldconfig dropped CONFIG_STATIC=y"
        grep -q '^# CONFIG_PIE is not set$' .config || die "BusyBox .config still enables PIE"
        make -j"$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 2)" \
            ARCH=arm64 CROSS_COMPILE="$CROSS_COMPILE" busybox >/dev/null
    )

    BUSYBOX_BIN="$bb_src/busybox"
    verify_busybox "$BUSYBOX_BIN"
    mkdir -p "$CACHE_DIR"
    cp "$BUSYBOX_BIN" "$CACHE_DIR/busybox-aarch64-static"
    printf 'Built static BusyBox: %s\n' "$CACHE_DIR/busybox-aarch64-static" >&2
    BUSYBOX_BIN="$CACHE_DIR/busybox-aarch64-static"
}

copy_modules() {
    [ -n "$MODULES_DIR" ] || return 0
    [ -d "$MODULES_DIR" ] || die "M2091_INITRAMFS_MODULES_DIR is not a directory: $MODULES_DIR"
    printf 'Including modules from %s\n' "$MODULES_DIR" >&2
    mkdir -p "$STAGE_DIR/lib/modules"
    cp -R "$MODULES_DIR"/. "$STAGE_DIR/lib/modules/"
}

write_init_script() {
    cat > "$STAGE_DIR/init" <<'EOF'
#!/bin/busybox sh
# Meizu 17 Pro (m2091) reverse-jumper mainline initramfs PID 1.
# Default: kexec the stock Flyme kernel from /mnt/custom/flyme/.
# Vol+ at boot or /mnt/custom/boot-mainline.flag: switch_root into Debian.
# Emergency access: USB gadget net 172.16.42.1/24 (host: 172.16.42.2/24), telnet port 23.

set -u
PATH=/bin:/sbin:/usr/bin:/usr/sbin
export PATH

mkdir -p /proc /sys /dev /run /tmp /mnt/custom /newroot
mount -t devtmpfs devtmpfs /dev 2>/dev/null || true
mkdir -p /dev/pts /dev/block/by-name /sys/kernel/config /sys/fs/pstore
mount -t proc proc /proc 2>/dev/null || true
mount -t sysfs sysfs /sys 2>/dev/null || true
mount -t devpts devpts /dev/pts 2>/dev/null || true
mount -t tmpfs -o mode=0755 tmpfs /run 2>/dev/null || true
mount -t tmpfs -o mode=1777 tmpfs /tmp 2>/dev/null || true
mount -t configfs none /sys/kernel/config 2>/dev/null || true
mount -t pstore pstore /sys/fs/pstore 2>/dev/null || true

[ -c /dev/console ] || mknod -m 600 /dev/console c 5 1 2>/dev/null || true
[ -c /dev/null ] || mknod -m 666 /dev/null c 1 3 2>/dev/null || true

FLYME_DIR=/mnt/custom/flyme
FLAG_FILE=/mnt/custom/boot-mainline.flag
CUSTOM_DEV=""

log() {
    msg="[m2091-router] $*"
    printf '%s\n' "$msg"
    printf '<6>%s\n' "$msg" > /dev/kmsg 2>/dev/null || true
}

find_part_dev() {
    name=$1
    for base in /dev/block/by-name /dev/disk/by-partlabel /dev/block/platform/*/by-name; do
        if [ -e "$base/$name" ]; then
            readlink -f "$base/$name" 2>/dev/null || printf '%s\n' "$base/$name"
            return 0
        fi
    done
    for uevent in /sys/class/block/*/uevent; do
        [ -r "$uevent" ] || continue
        if grep -qx "PARTNAME=$name" "$uevent" 2>/dev/null; then
            devname=$(grep '^DEVNAME=' "$uevent" | head -n 1 | cut -d= -f2)
            if [ -n "$devname" ] && [ -e "/dev/$devname" ]; then
                printf '/dev/%s\n' "$devname"
                return 0
            fi
        fi
    done
    return 1
}

# Try mounting a candidate at /mnt/custom. allow_rw=1 only for the known
# PARTNAME=custom device, in case a journal replay is required. Unknown
# partitions are only ever probed read-only.
try_mount_candidate() {
    mc_dev=$1
    mc_allow_rw=${2:-0}
    if mount -t ext4 -o ro,noatime "$mc_dev" /mnt/custom 2>/dev/null; then
        if [ -f /mnt/custom/linux-rootfs.img ] || [ -d /mnt/custom/flyme ]; then
            CUSTOM_DEV=$mc_dev
            log "mounted custom partition $mc_dev read-only"
            return 0
        fi
        umount /mnt/custom 2>/dev/null || true
    fi
    if [ "$mc_allow_rw" = "1" ]; then
        if mount -t ext4 -o rw,noatime "$mc_dev" /mnt/custom 2>/dev/null; then
            if [ -f /mnt/custom/linux-rootfs.img ] || [ -d /mnt/custom/flyme ]; then
                CUSTOM_DEV=$mc_dev
                log "mounted custom partition $mc_dev read-write (ro mount was refused)"
                return 0
            fi
            umount /mnt/custom 2>/dev/null || true
        fi
    fi
    return 1
}

mount_custom_partition() {
    tries=0
    while [ "$tries" -lt 30 ]; do
        mdev -s 2>/dev/null || true
        cand=$(find_part_dev custom 2>/dev/null) || cand=""
        if [ -n "$cand" ] && [ -b "$cand" ]; then
            if try_mount_candidate "$cand" 1; then
                return 0
            fi
        fi
        # Fallback for kernels without PARTNAME in /sys/.../uevent: probe partition
        # nodes read-only and look for our marker files. Never mounts anything rw.
        for p in /dev/sd*[0-9]* /dev/mmcblk*p* /dev/block/sd*[0-9]*; do
            [ -b "$p" ] || continue
            [ "$p" = "$cand" ] && continue
            if try_mount_candidate "$p" 0; then
                return 0
            fi
        done
        tries=$((tries + 1))
        sleep 1
    done
    return 1
}

setup_usb_gadget() {
    if [ -f /usr/sbin/setup-usb-gadget.sh ]; then
        sh /usr/sbin/setup-usb-gadget.sh || log "USB gadget setup reported a failure"
    else
        log "WARN: /usr/sbin/setup-usb-gadget.sh missing"
        return 0
    fi
    iface=""
    for _ in 1 2 3 4 5; do
        for cand_if in usb0 rndis0 usb_ether; do
            if [ -d "/sys/class/net/$cand_if" ]; then
                iface=$cand_if
                break
            fi
        done
        [ -n "$iface" ] && break
        sleep 1
    done
    if [ -n "$iface" ]; then
        ip link set dev "$iface" up 2>/dev/null || true
        ip addr flush dev "$iface" 2>/dev/null || true
        ip addr add 172.16.42.1/24 dev "$iface" 2>/dev/null || true
        log "USB network up: $iface 172.16.42.1/24"
    else
        log "WARN: USB gadget network interface not found"
    fi
}

start_emergency_shells() {
    # idempotent: called both from main flow and emergency_shell(); two
    # concurrent `sh </dev/ttyGS0` readers would split/interleave our
    # serial input bytes
    if [ -e /tmp/.emergency-shells-up ]; then
        return 0
    fi
    touch /tmp/.emergency-shells-up
    if command -v telnetd >/dev/null 2>&1; then
        telnetd -l /bin/sh -p 23 2>/dev/null || telnetd 2>/dev/null || true
        log "emergency telnetd listening on 172.16.42.1:23"
    fi
    if [ -c /dev/ttyGS0 ]; then
        setsid sh -c 'exec sh </dev/ttyGS0 >/dev/ttyGS0 2>&1' >/dev/null 2>&1 &
        log "ACM shell attached to /dev/ttyGS0"
    fi
    if [ -c /dev/console ]; then
        setsid sh -c 'exec sh -i </dev/console >/dev/console 2>&1' >/dev/null 2>&1 &
    fi
}

# Default route: decompress the original Flyme kernel into RAM, then kexec the
# untouched stock kernel + Magisk ramdisk + stock DTB with the captured cmdline.
boot_flyme() {
    [ -x /sbin/kexec ] || { log "ERROR: /sbin/kexec missing"; return 1; }
    [ -d "$FLYME_DIR" ] || { log "ERROR: $FLYME_DIR missing"; return 1; }
    for f in flyme-kernel.gz flyme-ramdisk.cpio.gz flyme-dtb flyme-cmdline.txt; do
        [ -s "$FLYME_DIR/$f" ] || { log "ERROR: missing/empty $FLYME_DIR/$f"; return 1; }
    done
    RAW_KERNEL=/run/flyme-kernel
    rm -f "$RAW_KERNEL"
    log "decompressing $FLYME_DIR/flyme-kernel.gz to $RAW_KERNEL"
    if ! gunzip -c "$FLYME_DIR/flyme-kernel.gz" > "$RAW_KERNEL"; then
        log "ERROR: gunzip of flyme-kernel.gz failed"
        rm -f "$RAW_KERNEL"
        return 1
    fi
    ksize=$(wc -c < "$RAW_KERNEL" | tr -d ' ')
    log "raw Flyme kernel size: $ksize bytes"
    if [ "$ksize" -lt 1000000 ]; then
        log "ERROR: decompressed Flyme kernel suspiciously small: $ksize"
        return 1
    fi
    FLYME_CMDLINE=$(tr -d '\r\n' < "$FLYME_DIR/flyme-cmdline.txt")
    if [ -z "$FLYME_CMDLINE" ]; then
        log "ERROR: flyme-cmdline.txt is empty"
        return 1
    fi
    log "kexec -l: stock Flyme kernel + stock ramdisk + stock dtb (cmdline ${#FLYME_CMDLINE} chars)"
    if ! /sbin/kexec -l "$RAW_KERNEL" \
            --initrd="$FLYME_DIR/flyme-ramdisk.cpio.gz" \
            --dtb="$FLYME_DIR/flyme-dtb" \
            --command-line="$FLYME_CMDLINE"; then
        log "ERROR: kexec -l failed"
        return 1
    fi
    log "kexec -e -> stock Flyme"
    /sbin/kexec -e
    log "ERROR: kexec -e returned"
    return 1
}

# Vol+/flag route: attach linux-rootfs.img and switch_root into Debian. Only
# returns on failure (switch_root replaces PID 1 on success).
switch_root_debian() {
    ROOTFS_IMG=/mnt/custom/linux-rootfs.img
    [ -f "$ROOTFS_IMG" ] || { log "ERROR: missing $ROOTFS_IMG"; return 1; }
    setup_usb_gadget
    # The custom partition is initially probed read-only. Remount it rw first,
    # otherwise a loop device over linux-rootfs.img is read-only and Debian /
    # comes up ro (which also breaks creating /mnt/debian-root).
    mount -o remount,rw /mnt/custom 2>/dev/null || log "WARN: remount /mnt/custom rw failed"
    modprobe loop 2>/dev/null || true
    LOOP_DEV=""
    for i in 0 1 2 3 4 5 6 7; do
        node=/dev/loop$i
        [ -b "$node" ] || mknod "$node" b 7 "$i" 2>/dev/null || true
        if losetup "$node" "$ROOTFS_IMG" 2>/dev/null; then
            LOOP_DEV=$node
            break
        fi
    done
    if [ -z "$LOOP_DEV" ]; then
        log "ERROR: losetup failed for $ROOTFS_IMG"
        return 1
    fi
    log "attached $ROOTFS_IMG to $LOOP_DEV"
    if ! mount -t ext4 -o rw,noatime "$LOOP_DEV" /newroot; then
        log "ERROR: failed to mount $LOOP_DEV at /newroot"
        losetup -d "$LOOP_DEV" 2>/dev/null || true
        return 1
    fi
    if [ ! -e /newroot/sbin/init ]; then
        log "ERROR: /newroot/sbin/init missing; refusing switch_root"
        umount /newroot 2>/dev/null || true
        losetup -d "$LOOP_DEV" 2>/dev/null || true
        return 1
    fi
    if grep -q ' /newroot ext4 rw' /proc/mounts; then
        log "Debian root $LOOP_DEV mounted read-write"
    else
        log "WARN: Debian root $LOOP_DEV mounted READ-ONLY"
    fi
    if grep -q ' /newroot ext4 rw' /proc/mounts; then
        log "Debian root $LOOP_DEV mounted read-write"
    else
        log "WARN: Debian root $LOOP_DEV mounted READ-ONLY"
    fi
    mkdir -p /newroot/dev /newroot/proc /newroot/sys /newroot/run /newroot/tmp /newroot/mnt/custom /newroot/mnt/debian-root || log "WARN: mkdir on /newroot failed"
    # Shared unencrypted Flyme userdata (DFE): mount it rw for Debian as /mnt/debian-root.
    ud=$(find_part_dev userdata 2>/dev/null) || ud=""
    if [ -n "$ud" ] && [ -b "$ud" ]; then
        out=$(mount -t f2fs -o rw,noatime,discard "$ud" /newroot/mnt/debian-root 2>&1)
        if [ $? -eq 0 ]; then
            log "mounted unencrypted userdata $ud at /mnt/debian-root (f2fs rw)"
        else
            log "WARN: f2fs mount failed: $out"
            out2=$(mount -t ext4 -o rw,noatime "$ud" /newroot/mnt/debian-root 2>&1)
            if [ $? -eq 0 ]; then
                log "mounted unencrypted userdata $ud at /mnt/debian-root (ext4 rw)"
            else
                log "WARN: failed to mount userdata $ud at /mnt/debian-root: $out2"
            fi
        fi
    else
        log "WARN: userdata partition not found"
    fi
    mount --move /dev /newroot/dev 2>/dev/null || log "WARN: move /dev failed"
    mount --move /proc /newroot/proc 2>/dev/null || log "WARN: move /proc failed"
    mount --move /sys /newroot/sys 2>/dev/null || log "WARN: move /sys failed"
    mount --move /run /newroot/run 2>/dev/null || log "WARN: move /run failed"
    mount --move /tmp /newroot/tmp 2>/dev/null || log "WARN: move /tmp failed"
    mount --move /mnt/custom /newroot/mnt/custom 2>/dev/null || log "WARN: move /mnt/custom failed"
    killall telnetd 2>/dev/null || true
    log "switch_root -> /newroot/sbin/init (Debian)"
    exec switch_root /newroot /sbin/init
    log "ERROR: switch_root failed"
    return 1
}

emergency_shell() {
    log "=== EMERGENCY INITRAMFS SHELL ==="
    log "USB net 172.16.42.1/24 (host 172.16.42.2/24), telnet 172.16.42.1, or ACM serial"
    setup_usb_gadget
    start_emergency_shells
    while true; do
        sleep 3600
    done
}

# ---------------------------------------------------------------------------
# Main routing flow
# ---------------------------------------------------------------------------
if ! mount_custom_partition; then
    log "ERROR: custom partition not found or not mountable after 30s"
    emergency_shell
fi

# Bring up the USB emergency channel unconditionally before route decisions.
setup_usb_gadget
start_emergency_shells

# Single-purpose mainline boot image: default and only route is Debian.
# Dual-boot is done by dd-swapping the boot partition from inside a RUNNING
# system (see to-flyme / to-linux.sh). The initramfs itself never writes
# partitions, so a bad script can never create a boot loop here.
log "route: mainline Debian (single-purpose boot image)"
if switch_root_debian; then
    :
fi
log "ERROR: Debian route failed; dropping to emergency shell"
emergency_shell
EOF
    chmod 0755 "$STAGE_DIR/init"
}

write_usb_gadget_script() {
    mkdir -p "$STAGE_DIR/usr/sbin"
    cat > "$STAGE_DIR/usr/sbin/setup-usb-gadget.sh" <<EOF
#!/bin/busybox sh
# Configure USB gadget: ECM or RNDIS network + ACM serial via ConfigFS.
set -u
PATH=/bin:/sbin:/usr/bin:/usr/sbin
NET_MODE="\${USB_NET_MODE:-$USB_NET_MODE}"

mkdir -p /sys/kernel/config
mount -t configfs none /sys/kernel/config 2>/dev/null || true
G=/sys/kernel/config/usb_gadget/g1
mkdir -p "\$G"
printf '0x1d6b\n' > "\$G/idVendor"
printf '0x0104\n' > "\$G/idProduct"
printf '0x0100\n' > "\$G/bcdDevice"
printf '0x0200\n' > "\$G/bcdUSB"
mkdir -p "\$G/strings/0x409"
printf 'Meizu\n' > "\$G/strings/0x409/manufacturer"
printf 'Meizu 17 Pro Mainline\n' > "\$G/strings/0x409/product"
printf 'm2091-0001\n' > "\$G/strings/0x409/serialnumber"
mkdir -p "\$G/configs/c.1/strings/0x409"
printf 'ECM/RNDIS + ACM\n' > "\$G/configs/c.1/strings/0x409/configuration"
printf '250\n' > "\$G/configs/c.1/MaxPower"

NET_FUNC=""
# macOS has no usable CDC-ECM driver (interface shows "cable unplugged");
# NCM is natively supported by macOS 10.11+, Linux and Windows 10+. Try
# NCM first, fall back to ECM, then RNDIS.
if [ "\$NET_MODE" = "auto" ] || [ "\$NET_MODE" = "ncm" ]; then
    mkdir -p "\$G/functions/ncm.usb0" 2>/dev/null && NET_FUNC=ncm.usb0
fi
if [ -z "\$NET_FUNC" ] && { [ "\$NET_MODE" = "ecm" ] || [ "\$NET_MODE" = "auto" ]; }; then
    mkdir -p "\$G/functions/ecm.usb0" 2>/dev/null && NET_FUNC=ecm.usb0
fi
if [ -z "\$NET_FUNC" ]; then
    mkdir -p "\$G/functions/rndis.usb0" 2>/dev/null && NET_FUNC=rndis.usb0
fi
if [ -z "\$NET_FUNC" ]; then
    printf 'ERROR: neither ecm.usb0 nor rndis.usb0 configfs function is available\n' >&2
    exit 1
fi

ln -sf "\$G/functions/\$NET_FUNC" "\$G/configs/c.1/\$NET_FUNC" 2>/dev/null || true
if mkdir -p "\$G/functions/acm.usb0" 2>/dev/null; then
    ln -sf "\$G/functions/acm.usb0" "\$G/configs/c.1/acm.usb0" 2>/dev/null || true
fi

tries=0
while [ "\$tries" -lt 20 ]; do
    udc=""
    for u in /sys/class/udc/*; do
        [ -e "\$u" ] || continue
        udc=\${u##*/}
        break
    done
    if [ -n "\$udc" ]; then
        if printf '%s\n' "\$udc" > "\$G/UDC" 2>/dev/null; then
            printf 'USB gadget bound to UDC %s (%s + acm)\n' "\$udc" "\$NET_FUNC"
            exit 0
        fi
    fi
    tries=\$((tries + 1))
    sleep 1
done
printf 'ERROR: no UDC appeared within 20s\n' >&2
exit 1
EOF
    chmod 0755 "$STAGE_DIR/usr/sbin/setup-usb-gadget.sh"
}

pack_newc_cpio() {
    # Pack $STAGE_DIR into a newc cpio without needing root to mknod on the build host.
    # Adds /dev/console and /dev/null device entries directly in the archive.
    python3 - "$STAGE_DIR" "$OUT_DIR/initramfs.cpio" <<'PYEOF'
import os
import stat
import sys

root = sys.argv[1]
out_path = sys.argv[2]

items = []
extra_devices = {
    "dev/console": (0o600, 0, 5, 1),
    "dev/null": (0o666, 0, 1, 3),
}

for dirpath, dirnames, filenames in os.walk(root):
    rel_dir = os.path.relpath(dirpath, root)
    if rel_dir != ".":
        items.append((rel_dir, None, stat.S_IFDIR | 0o755, 0, 0, 0, 0, b""))
    dirnames.sort()
    filenames.sort()
    for name in filenames:
        full = os.path.join(dirpath, name)
        rel = os.path.relpath(full, root)
        st = os.lstat(full)
        if stat.S_ISLNK(st.st_mode):
            target = os.readlink(full).encode()
            items.append((rel, None, stat.S_IFLNK | 0o777, 0, 0, 0, 0, target))
        elif stat.S_ISREG(st.st_mode):
            with open(full, "rb") as fh:
                data = fh.read()
            items.append((rel, None, stat.S_IFREG | stat.S_IMODE(st.st_mode),
                          0, 0, 0, 0, data))
        elif stat.S_ISCHR(st.st_mode) or stat.S_ISBLK(st.st_mode):
            items.append((rel, None, stat.S_IFMT(st.st_mode) | stat.S_IMODE(st.st_mode),
                          0, 0, os.major(st.st_rdev), os.minor(st.st_rdev), b""))

existing = {it[0] for it in items}
for rel, (mode, _uid, major, minor) in extra_devices.items():
    if rel not in existing:
        items.append((rel, None, stat.S_IFCHR | mode, 0, 0, major, minor, b""))

items.sort(key=lambda it: (it[0].count("/"), it[0]))

ino = 1
buf = bytearray()
def add_entry(name, mode, uid, gid, rdev_major, rdev_minor, data):
    global ino
    name_bytes = name.encode() + b"\0"
    fields = [
        ino, mode, uid, gid, 1, 0,
        len(data), 0, 0, rdev_major, rdev_minor,
        len(name_bytes), 0
    ]
    header = b"070701" + b"".join(f"{v:08x}".encode() for v in fields)
    buf.extend(header)
    buf.extend(name_bytes)
    while len(buf) % 4:
        buf.append(0)
    buf.extend(data)
    while len(buf) % 4:
        buf.append(0)
    ino += 1

for name, _x, mode, uid, gid, maj, minr, data in items:
    add_entry(name, mode, uid, gid, maj, minr, data)
add_entry("TRAILER!!!", 0, 0, 0, 0, 0, b"")

with open(out_path, "wb") as fh:
    fh.write(buf)
PYEOF
}

resolve_kexec_bin() {
    if [ -z "$KEXEC_BIN" ] && [ -f "$OUT_DIR/kexec-aarch64-static" ]; then
        KEXEC_BIN="$OUT_DIR/kexec-aarch64-static"
    fi
    [ -n "$KEXEC_BIN" ] || die "KEXEC_BIN not set and $OUT_DIR/kexec-aarch64-static not found. Build static AArch64 kexec-tools (see .github/workflows/build-initramfs.yml) or pass KEXEC_BIN=..."
    verify_static_arm64 kexec "$KEXEC_BIN"
}

resolve_keycheck_bin() {
    if [ -z "$KEYCHECK_BIN" ] && [ -f "$OUT_DIR/m2091-keycheck-aarch64-static" ]; then
        KEYCHECK_BIN="$OUT_DIR/m2091-keycheck-aarch64-static"
    fi
    if [ -n "$KEYCHECK_BIN" ]; then
        verify_static_arm64 m2091-keycheck "$KEYCHECK_BIN"
        return 0
    fi
    kc_src="$REPO_DIR/scripts/initramfs-utils/m2091-keycheck.c"
    [ -f "$kc_src" ] || die "m2091-keycheck source missing: $kc_src"
    kc_cc="${CROSS_COMPILE}gcc"
    command -v "$kc_cc" >/dev/null 2>&1 || die "KEYCHECK_BIN not set and cross compiler '$kc_cc' not found"
    kc_out="$OUT_DIR/m2091-keycheck-aarch64-static"
    printf 'Compiling static m2091-keycheck with %s\n' "$kc_cc" >&2
    "$kc_cc" -static -Os -s -Wall -Wextra -o "$kc_out" "$kc_src" || die "failed to compile m2091-keycheck"
    KEYCHECK_BIN="$kc_out"
    verify_static_arm64 m2091-keycheck "$KEYCHECK_BIN"
}

main() {
    command -v python3 >/dev/null 2>&1 || die "python3 is required to pack initramfs.cpio"

    case "$INITRAMFS_OUT" in
        /dev/*) die "Refusing to write initramfs output under /dev: $INITRAMFS_OUT" ;;
    esac
    if [ -b "$INITRAMFS_OUT" ]; then
        die "Refusing to overwrite a block device: $INITRAMFS_OUT"
    fi
    mkdir -p "$(dirname -- "$INITRAMFS_OUT")"

    build_busybox
    resolve_kexec_bin
    resolve_keycheck_bin

    rm -rf "$STAGE_DIR"
    mkdir -p "$STAGE_DIR/bin" "$STAGE_DIR/sbin" "$STAGE_DIR/usr/bin" \
             "$STAGE_DIR/usr/sbin" "$STAGE_DIR/etc" "$STAGE_DIR/dev" \
             "$STAGE_DIR/proc" "$STAGE_DIR/sys" "$STAGE_DIR/tmp" \
             "$STAGE_DIR/run" "$STAGE_DIR/mnt/custom" "$STAGE_DIR/newroot" \
             "$STAGE_DIR/lib/firmware"

    cp "$BUSYBOX_BIN" "$STAGE_DIR/bin/busybox"
    chmod 0755 "$STAGE_DIR/bin/busybox"
    cp "$KEXEC_BIN" "$STAGE_DIR/sbin/kexec"
    chmod 0755 "$STAGE_DIR/sbin/kexec"
    cp "$KEYCHECK_BIN" "$STAGE_DIR/bin/m2091-keycheck"
    chmod 0755 "$STAGE_DIR/bin/m2091-keycheck"

    # Create applet symlinks manually (the AArch64 binary cannot be executed on the build host).
    for applet in \
        sh ash mount umount switch_root losetup mdev blkid dd tr grep cut \
        head tail sed awk find basename dirname readlink mkdir mknod sleep \
        sync cat echo printf ls test '[' chmod chown cp mv rm ln touch dmesg \
        insmod modprobe poweroff reboot halt mountpoint getty cttyhack env \
        ps kill killall pkill ip ifconfig udhcpc telnetd setsid gzip gunzip zcat; do
        ln -sf busybox "$STAGE_DIR/bin/$applet"
    done
    ln -sf /bin/busybox "$STAGE_DIR/sbin/switch_root"
    ln -sf /bin/busybox "$STAGE_DIR/sbin/losetup"
    ln -sf /bin/busybox "$STAGE_DIR/sbin/mdev"

    write_init_script
    write_usb_gadget_script
    copy_modules

    printf 'firmware files go here (for example ath11k/WCN3990 bdwlan files)\n' \
        > "$STAGE_DIR/lib/firmware/README"

    pack_newc_cpio
    gzip -9 -c "$OUT_DIR/initramfs.cpio" > "$INITRAMFS_OUT"
    rm -f "$OUT_DIR/initramfs.cpio"

    size=$(wc -c < "$INITRAMFS_OUT" | tr -d ' ')
    sha=$(sha256_host "$INITRAMFS_OUT")
    {
        printf 'initramfs_built_utc=%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
        printf 'busybox_version=%s\n' "$BUSYBOX_VERSION"
        printf 'usb_net_mode=%s\n' "$USB_NET_MODE"
        printf 'output=%s\n' "$INITRAMFS_OUT"
        printf 'size_bytes=%s\n' "$size"
        printf 'sha256=%s\n' "$sha"
        printf 'kexec_sha256=%s\n' "$(sha256_host "$KEXEC_BIN")"
        printf 'keycheck_sha256=%s\n' "$(sha256_host "$KEYCHECK_BIN")"
    } > "$OUT_DIR/initramfs-build-info.txt"

    printf '\nInitramfs complete:\n'
    ls -lh "$INITRAMFS_OUT"
    printf 'SHA-256: %s\n' "$sha"
    printf 'Staging root: %s\n' "$STAGE_DIR"
    printf 'Initramfs info: %s/initramfs-build-info.txt\n' "$OUT_DIR"
}

main "$@"