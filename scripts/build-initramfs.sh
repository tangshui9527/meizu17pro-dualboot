#!/bin/sh
# Build the m2091 initramfs (BusyBox static, AArch64) for Branch A recovery boot.
#
# What the generated /init does, in order:
#   1. Mount devtmpfs/proc/sysfs and clear ONLY the 32-byte BCB command field in misc
#      when it contains "boot-recovery" (prevents a recovery boot loop).
#   2. Bring up a ConfigFS USB gadget: ECM or RNDIS network + ACM serial, device IP
#      172.16.42.1/24, plus an emergency telnetd/console shell.
#   3. Wait for the custom partition, mount it rw at /mnt/custom, attach
#      /mnt/custom/linux-rootfs.img to /dev/loop*, mount ext4 at /newroot,
#      move /mnt/custom to /newroot/mnt/custom, and switch_root to /sbin/init.
#
# Safety:
#   - Host-side script only writes under the output directory.
#   - Embedded /init only writes to the 32-byte misc BCB command field when needed.
#   - It never formats, repartitions, or touches userdata/super/metadata.
#
# Usage:
#   sh scripts/build-initramfs.sh
#
# Optional env:
#   BUSYBOX_BIN=/path/to/static-aarch64-busybox   use an existing static binary
#   BUSYBOX_SRC=/path/to/busybox-source            compile this source tree
#   BUSYBOX_VERSION=1.36.1                         source tarball version to download
#   CROSS_COMPILE=aarch64-linux-gnu-               cross toolchain prefix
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

verify_busybox() {
    v_bin=$1
    is_aarch64_elf "$v_bin" || die "BusyBox is not an AArch64 ELF: $v_bin"
    if command -v file >/dev/null 2>&1; then
        if ! file "$v_bin" | grep -Eq 'statically linked|static-pie'; then
            die "BusyBox is not statically linked (initramfs has no libc): $(file "$v_bin")"
        fi
    else
        warn "Host has no 'file' command; cannot verify BusyBox is statically linked"
    fi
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
# Meizu 17 Pro (m2091) mainline initramfs PID 1.
# Emergency access: USB gadget net 172.16.42.1/24 (host: 172.16.42.2/24), telnet port 23.

set -u
PATH=/bin:/sbin:/usr/bin:/usr/sbin

mkdir -p /proc /sys /dev /run /tmp /mnt/custom /newroot
mount -t devtmpfs devtmpfs /dev 2>/dev/null || true
mount -t proc proc /proc 2>/dev/null || true
mount -t sysfs sysfs /sys 2>/dev/null || true
mount -t devpts devpts /dev/pts 2>/dev/null || true
mount -t tmpfs -o mode=0755 tmpfs /run 2>/dev/null || true
mount -t tmpfs -o mode=1777 tmpfs /tmp 2>/dev/null || true
mkdir -p /dev/pts /dev/block/by-name /sys/kernel/config /sys/fs/pstore

[ -c /dev/console ] || mknod -m 600 /dev/console c 5 1 2>/dev/null || true
[ -c /dev/null ] || mknod -m 666 /dev/null c 1 3 2>/dev/null || true

log() {
    msg="[m2091-initramfs] $*"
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

clear_bcb() {
    misc_dev=$(find_part_dev misc) || return 1
    # BCB command field is exactly the first 32 bytes of misc. Never clear the rest.
    cmd=$(dd if="$misc_dev" bs=1 count=32 2>/dev/null | tr -d '\000')
    case "$cmd" in
        *boot-recovery*)
            log "clearing misc BCB command field (32 bytes at offset 0) on $misc_dev"
            dd if=/dev/zero of="$misc_dev" bs=1 count=32 conv=notrunc 2>/dev/null || return 1
            sync
            ;;
        *)
            log "misc BCB not set to boot-recovery; no write needed"
            ;;
    esac
    return 0
}

mount -t pstore pstore /sys/fs/pstore 2>/dev/null || true

# Wait briefly for UFS misc to appear, then clear BCB as early as possible.
tries=0
while [ "$tries" -lt 10 ]; do
    mdev -s 2>/dev/null || true
    if clear_bcb; then
        BCB_CLEARED=1
        break
    fi
    BCB_CLEARED=0
    tries=$((tries + 1))
    sleep 1
done

if [ -f /usr/sbin/setup-usb-gadget.sh ]; then
    sh /usr/sbin/setup-usb-gadget.sh || log "USB gadget setup reported a failure"
fi

# Bring the gadget's network interface up with the fixed USB debug address.
iface=""
for _ in 1 2 3 4 5; do
    for cand in usb0 rndis0 usb_ether; do
        if [ -d "/sys/class/net/$cand" ]; then
            iface=$cand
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

if command -v telnetd >/dev/null 2>&1; then
    telnetd -l /bin/sh -p 23 2>/dev/null || telnetd 2>/dev/null || true
    log "emergency telnetd listening on 172.16.42.1:23"
fi

if [ -c /dev/ttyGS0 ]; then
    setsid sh -c 'exec sh </dev/ttyGS0 >/dev/ttyGS0 2>&1' >/dev/null 2>&1 &
    log "ACM shell attached to /dev/ttyGS0"
fi

CUSTOM_DEV=""
MOUNT_CUSTOM_OK=0
ROOTFS_MOUNTED=0
ROOTFS_IMG=/mnt/custom/linux-rootfs.img

log "waiting for custom partition"
tries=0
while [ "$tries" -lt 30 ]; do
    mdev -s 2>/dev/null || true
    custom_try=$(find_part_dev custom 2>/dev/null) || custom_try=""
    if [ -n "$custom_try" ] && [ -b "$custom_try" ]; then
        CUSTOM_DEV=$custom_try
        break
    fi
    tries=$((tries + 1))
    sleep 1
done

if [ -z "$CUSTOM_DEV" ]; then
    log "ERROR: custom partition not found after 30s"
else
    log "custom partition: $CUSTOM_DEV"
    if [ "$BCB_CLEARED" -eq 0 ]; then
        log "retrying misc BCB cleanup now that UFS is up"
        clear_bcb || log "WARN: misc BCB cleanup retry failed"
    fi
    if mount -t ext4 -o rw,noatime "$CUSTOM_DEV" /mnt/custom; then
        MOUNT_CUSTOM_OK=1
        log "mounted $CUSTOM_DEV at /mnt/custom"
    else
        log "ERROR: failed to mount custom ext4 at /mnt/custom"
    fi
fi

if [ "$MOUNT_CUSTOM_OK" -eq 1 ] && [ -f "$ROOTFS_IMG" ]; then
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
    if [ -n "$LOOP_DEV" ]; then
        log "attached $ROOTFS_IMG to $LOOP_DEV"
        if mount -t ext4 -o rw,noatime "$LOOP_DEV" /newroot; then
            ROOTFS_MOUNTED=1
        else
            log "ERROR: failed to mount $LOOP_DEV at /newroot"
            losetup -d "$LOOP_DEV" 2>/dev/null || true
        fi
    else
        log "ERROR: losetup failed for $ROOTFS_IMG"
    fi
else
    log "ERROR: rootfs image not available at $ROOTFS_IMG"
fi

if [ "$ROOTFS_MOUNTED" -eq 1 ]; then
    mkdir -p /newroot/dev /newroot/proc /newroot/sys /newroot/run /newroot/tmp /newroot/mnt/custom
    mount --move /dev /newroot/dev 2>/dev/null || log "WARN: move /dev failed"
    mount --move /proc /newroot/proc 2>/dev/null || log "WARN: move /proc failed"
    mount --move /sys /newroot/sys 2>/dev/null || log "WARN: move /sys failed"
    mount --move /run /newroot/run 2>/dev/null || log "WARN: move /run failed"
    mount --move /tmp /newroot/tmp 2>/dev/null || log "WARN: move /tmp failed"
    mount --move /mnt/custom /newroot/mnt/custom 2>/dev/null || log "WARN: move /mnt/custom failed"
    killall telnetd 2>/dev/null || true
    log "switch_root -> /newroot/sbin/init"
    exec switch_root /newroot /sbin/init
    log "ERROR: switch_root failed"
fi

log "=== EMERGENCY INITRAMFS SHELL ==="
log "USB net device IP 172.16.42.1/24; set host IP 172.16.42.2/24 and telnet 172.16.42.1"
if command -v telnetd >/dev/null 2>&1; then
    telnetd -l /bin/sh -p 23 2>/dev/null || telnetd 2>/dev/null || true
fi
exec sh -i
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
if [ "\$NET_MODE" = "ecm" ] || [ "\$NET_MODE" = "auto" ]; then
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

    rm -rf "$STAGE_DIR"
    mkdir -p "$STAGE_DIR/bin" "$STAGE_DIR/sbin" "$STAGE_DIR/usr/bin" \
             "$STAGE_DIR/usr/sbin" "$STAGE_DIR/etc" "$STAGE_DIR/dev" \
             "$STAGE_DIR/proc" "$STAGE_DIR/sys" "$STAGE_DIR/tmp" \
             "$STAGE_DIR/run" "$STAGE_DIR/mnt/custom" "$STAGE_DIR/newroot" \
             "$STAGE_DIR/lib/firmware"

    cp "$BUSYBOX_BIN" "$STAGE_DIR/bin/busybox"
    chmod 0755 "$STAGE_DIR/bin/busybox"

    # Create applet symlinks manually (the AArch64 binary cannot be executed on the build host).
    for applet in \
        sh ash mount umount switch_root losetup mdev blkid dd tr grep cut \
        head tail sed awk find basename dirname readlink mkdir mknod sleep \
        sync cat echo printf ls test '[' chmod chown cp mv rm ln touch dmesg \
        insmod modprobe poweroff reboot halt mountpoint getty cttyhack env \
        ps kill killall pkill ip ifconfig udhcpc telnetd setsid; do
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
    } > "$OUT_DIR/initramfs-build-info.txt"

    printf '\nInitramfs complete:\n'
    ls -lh "$INITRAMFS_OUT"
    printf 'SHA-256: %s\n' "$sha"
    printf 'Staging root: %s\n' "$STAGE_DIR"
    printf 'Initramfs info: %s/initramfs-build-info.txt\n' "$OUT_DIR"
}

main "$@"