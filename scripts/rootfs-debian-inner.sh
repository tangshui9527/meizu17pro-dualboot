#!/bin/sh
# Inner builder for scripts/build-rootfs.sh.
# Runs as root inside an arm64 Debian bookworm/trixie builder container (or an
# equivalent native Debian arm64 host). It only creates a regular image file;
# it never opens a host/phone block device and never formats a partition.

set -eu

DEBIAN_SUITE=${DEBIAN_SUITE:-bookworm}
DEBIAN_MIRROR=${DEBIAN_MIRROR:-http://deb.debian.org/debian}
ROOTFS_SIZE_MB=${ROOTFS_SIZE_MB:-850}
ROOT_PASSWORD=${ROOT_PASSWORD:-meizu}
OUT_DIR=${OUT_DIR:-/out}
WORK_DIR=${WORK_DIR:-/work}
ROOTFS_IMAGE_NAME=${ROOTFS_IMAGE_NAME:-linux-rootfs.img}
SSH_PUBKEY=${SSH_PUBKEY:-}
ROOTFS_EXTRA_PACKAGES=${ROOTFS_EXTRA_PACKAGES:-}

ROOTFS="$WORK_DIR/rootfs"
OUT_IMG="$OUT_DIR/$ROOTFS_IMAGE_NAME"
PART_IMG="$OUT_IMG.part"

export DEBIAN_FRONTEND=noninteractive
export LC_ALL=C
export M2091_ROOT_PASSWORD="$ROOT_PASSWORD"

die() {
    printf 'ERROR(rootfs-inner): %s\n' "$*" >&2
    exit 1
}

case "$DEBIAN_SUITE" in
    bookworm|trixie) ;;
    *) die "Unsupported Debian suite '$DEBIAN_SUITE' (use bookworm or trixie)" ;;
esac
case "$ROOTFS_SIZE_MB" in
    ''|*[!0-9]*) die "ROOTFS_SIZE_MB must be an integer" ;;
esac
[ "$ROOTFS_SIZE_MB" -ge 512 ] || die "ROOTFS_SIZE_MB is too small (minimum 512)"
case "$OUT_IMG" in
    /dev/*) die "refusing to write image under /dev: $OUT_IMG" ;;
esac
[ ! -b "$OUT_IMG" ] || die "refusing to write to block device: $OUT_IMG"

apt-get update
apt-get install -y --no-install-recommends debootstrap debian-archive-keyring e2fsprogs ca-certificates

HOST_ARCH=$(dpkg --print-architecture 2>/dev/null || echo unknown)
QEMU_BIN=""
if [ "$HOST_ARCH" != "arm64" ]; then
    apt-get install -y --no-install-recommends qemu-user-static
    QEMU_BIN=/usr/bin/qemu-aarch64-static
    [ -x "$QEMU_BIN" ] || die "qemu-aarch64-static not installed"
fi

rm -rf "$ROOTFS"
mkdir -p "$ROOTFS" "$WORK_DIR" "$OUT_DIR"

printf 'debootstrap %s arm64/minbase -> %s\n' "$DEBIAN_SUITE" "$ROOTFS"
debootstrap --arch=arm64 --variant=minbase --foreign --components=main \
    "$DEBIAN_SUITE" "$ROOTFS" "$DEBIAN_MIRROR"

mkdir -p "$ROOTFS/dev" "$ROOTFS/proc" "$ROOTFS/sys" "$ROOTFS/tmp" "$ROOTFS/run"
[ -e "$ROOTFS/dev/null" ] || mknod -m 666 "$ROOTFS/dev/null" c 1 3
[ -e "$ROOTFS/dev/zero" ] || mknod -m 666 "$ROOTFS/dev/zero" c 1 5
[ -e "$ROOTFS/dev/random" ] || mknod -m 666 "$ROOTFS/dev/random" c 1 8
[ -e "$ROOTFS/dev/urandom" ] || mknod -m 666 "$ROOTFS/dev/urandom" c 1 9
[ -e "$ROOTFS/dev/tty" ] || mknod -m 666 "$ROOTFS/dev/tty" c 5 0
cp /etc/resolv.conf "$ROOTFS/etc/resolv.conf"

if [ -n "$QEMU_BIN" ]; then
    cp "$QEMU_BIN" "$ROOTFS/usr/bin/qemu-aarch64-static"
    chroot "$ROOTFS" /usr/bin/qemu-aarch64-static /bin/sh /debootstrap/debootstrap --second-stage
else
    chroot "$ROOTFS" /debootstrap/debootstrap --second-stage
fi

# Run a shell snippet inside the arm64 rootfs, using qemu-user-static when needed.
rootfs_sh() {
    if [ -n "$QEMU_BIN" ]; then
        chroot "$ROOTFS" /usr/bin/qemu-aarch64-static /bin/sh -s
    else
        chroot "$ROOTFS" /bin/sh -s
    fi
}

# Keep images lean: no docs/man/info, only en_US/C locale catalogs.
mkdir -p "$ROOTFS/etc/dpkg/dpkg.cfg.d"
cat > "$ROOTFS/etc/dpkg/dpkg.cfg.d/01_nodoc" <<'EOF'
path-exclude /usr/share/doc/*
path-include /usr/share/doc/*/copyright
path-exclude /usr/share/man/*
path-exclude /usr/share/info/*
path-exclude /usr/share/groff/*
path-exclude /usr/share/lintian/*
path-exclude /usr/share/linda/*
path-exclude /usr/share/locale/*
path-include /usr/share/locale/en*
path-include /usr/share/locale/C*
EOF

# Prevent package postinst scripts from starting daemons during the chroot build.
mkdir -p "$ROOTFS/usr/sbin"
cat > "$ROOTFS/usr/sbin/policy-rc.d" <<'EOF'
#!/bin/sh
exit 101
EOF
chmod 755 "$ROOTFS/usr/sbin/policy-rc.d"

# Core packages requested for the 850 MiB debug/network rootfs.
# sysvinit-core is chosen instead of systemd for a smaller, simpler headless rootfs.
PACKAGES="sysvinit-core initscripts ifupdown openssh-server iproute2 iputils-ping isc-dhcp-client wpasupplicant iw ca-certificates vim-tiny usbutils i2c-tools evtest locales"
if [ -n "$ROOTFS_EXTRA_PACKAGES" ]; then
    PACKAGES="$PACKAGES $ROOTFS_EXTRA_PACKAGES"
fi
M2091_PACKAGES="$PACKAGES"
export M2091_PACKAGES

rootfs_sh <<'EOF'
set -eu
export DEBIAN_FRONTEND=noninteractive
apt-get update
# Install each package explicitly without relying on unquoted word splitting.
set -- $M2091_PACKAGES
apt-get install -y --no-install-recommends "$@"
apt-get clean
EOF

# Locale: keep en_US.UTF-8; C.UTF-8 is built into glibc.
printf 'en_US.UTF-8 UTF-8\n' > "$ROOTFS/etc/locale.gen"
rootfs_sh <<'EOF'
set -eu
locale-gen
update-locale LANG=en_US.UTF-8 LC_ALL=C.UTF-8
EOF

# System identity and networking.
printf 'meizu-m2091\n' > "$ROOTFS/etc/hostname"
cat > "$ROOTFS/etc/hosts" <<'EOF'
127.0.0.1 localhost
127.0.1.1 meizu-m2091
172.16.42.1 meizu-m2091
::1 localhost ip6-localhost ip6-loopback
EOF

mkdir -p "$ROOTFS/etc/network/interfaces.d"
cat > "$ROOTFS/etc/network/interfaces" <<'EOF'
source /etc/network/interfaces.d/*

auto lo
iface lo inet loopback

# USB gadget network (initramfs also configures this; keep it up after switch_root).
auto usb0
iface usb0 inet static
    address 172.16.42.1
    netmask 255.255.255.0
EOF

mkdir -p "$ROOTFS/etc/wpa_supplicant"
cat > "$ROOTFS/etc/wpa_supplicant/wpa_supplicant.conf.example" <<'EOF'
# Copy to /etc/wpa_supplicant/wpa_supplicant.conf and replace SSID/PSK.
# Then add a wlan0 stanza to /etc/network/interfaces (do not enable before Wi-Fi firmware is installed).
country=CN
ctrl_interface=DIR=/run/wpa_supplicant GROUP=netdev
update_config=1
network={
    ssid="YOUR_SSID"
    psk="YOUR_PASSWORD"
}
EOF
cat > "$ROOTFS/etc/network/interfaces.wlan0.example" <<'EOF'
# After installing Wi-Fi firmware under /lib/firmware and configuring
# /etc/wpa_supplicant/wpa_supplicant.conf, append to /etc/network/interfaces:
#
# auto wlan0
# iface wlan0 inet dhcp
#     wpa-conf /etc/wpa_supplicant/wpa_supplicant.conf
EOF

# tmpfs over volatile paths so logs and apt caches cannot fill the 850 MiB image.
mkdir -p "$ROOTFS/tmp" "$ROOTFS/var/log" "$ROOTFS/var/cache/apt/archives"
cat > "$ROOTFS/etc/fstab" <<'EOF'
# <file system> <mount point> <type> <options> <dump> <pass>
tmpfs /tmp tmpfs rw,nosuid,nodev,size=512M 0 0
tmpfs /var/log tmpfs rw,nosuid,nodev,size=128M 0 0
tmpfs /var/cache/apt/archives tmpfs rw,nosuid,nodev,size=256M 0 0
EOF

# SSH: root login with password (or an optional authorized key), host keys generated.
mkdir -p "$ROOTFS/etc/ssh/sshd_config.d" "$ROOTFS/root/.ssh"
chmod 700 "$ROOTFS/root/.ssh"
if [ -n "$SSH_PUBKEY" ]; then
    printf '%s\n' "$SSH_PUBKEY" > "$ROOTFS/root/.ssh/authorized_keys"
    chmod 600 "$ROOTFS/root/.ssh/authorized_keys"
fi
cat > "$ROOTFS/etc/ssh/sshd_config.d/10-m2091.conf" <<'EOF'
PermitRootLogin yes
PasswordAuthentication yes
PubkeyAuthentication yes
EOF

rootfs_sh <<'EOF'
set -eu
printf 'root:%s\n' "$M2091_ROOT_PASSWORD" | chpasswd
ssh-keygen -A
EOF

# Make sysvinit start networking and ssh automatically. policy-rc.d prevents
# package scripts from starting daemons during the image build.
if [ -f "$ROOTFS/usr/sbin/policy-rc.d" ]; then
    rm -f "$ROOTFS/usr/sbin/policy-rc.d"
fi
rootfs_sh <<'EOF'
set -eu
if command -v update-rc.d >/dev/null 2>&1; then
    update-rc.d ssh defaults >/dev/null 2>&1 || true
    update-rc.d networking defaults >/dev/null 2>&1 || true
    [ -x /etc/init.d/mountall.sh ] && update-rc.d mountall.sh defaults >/dev/null 2>&1 || true
fi
apt-get clean
rm -rf /var/lib/apt/lists/* /var/cache/apt/archives/*.deb /tmp/* /var/tmp/*
EOF

# Remove docs/man/info and non-English/non-C locale catalogs left by the base layer.
rm -rf "$ROOTFS"/usr/share/doc/* "$ROOTFS"/usr/share/man/* "$ROOTFS"/usr/share/info/* \
       "$ROOTFS"/usr/share/groff/* "$ROOTFS"/usr/share/lintian/* "$ROOTFS"/usr/share/linda/*
if [ -d "$ROOTFS/usr/share/locale" ]; then
    find "$ROOTFS/usr/share/locale" -mindepth 1 -maxdepth 1 \
        ! -name 'en*' ! -name 'C*' -exec rm -rf {} +
fi
rm -f "$ROOTFS/usr/bin/qemu-aarch64-static" "$ROOTFS/usr/sbin/policy-rc.d"

# Keep firmware placeholder and a tiny rootfs README.
mkdir -p "$ROOTFS/lib/firmware"
printf 'Install extracted Wi-Fi/Bluetooth firmware here (e.g. ath11k/WCN3990 files).\n' \
    > "$ROOTFS/lib/firmware/README.m2091"
cat > "$ROOTFS/etc/motd" <<'EOF'
Meizu 17 Pro (m2091) Debian arm64 mainline Linux rootfs
USB gadget SSH: ssh root@172.16.42.1 (host IP 172.16.42.2/24)
EOF

ROOTFS_KIB=$(du -sk "$ROOTFS" | awk '{print $1}')
printf 'Populated rootfs size: %s KiB (%.1f MiB)\n' "$ROOTFS_KIB" \
    "$(awk -v k="$ROOTFS_KIB" 'BEGIN { printf "%.1f", k / 1024 }')"
if [ "$ROOTFS_KIB" -gt $(( (ROOTFS_SIZE_MB - 64) * 1024 )) ]; then
    die "populated rootfs is too large for a ${ROOTFS_SIZE_MB} MiB image (need at least 64 MiB headroom)"
fi

rm -f "$PART_IMG" "$OUT_IMG" "$OUT_IMG.sha256"
truncate -s "${ROOTFS_SIZE_MB}M" "$PART_IMG"
mke2fs -t ext4 -F -L linux-rootfs -m 1 -d "$ROOTFS" "$PART_IMG"
e2fsck -fn "$PART_IMG"

EXPECTED_BYTES=$((ROOTFS_SIZE_MB * 1048576))
ACTUAL_BYTES=$(wc -c < "$PART_IMG" | tr -d ' ')
[ "$ACTUAL_BYTES" -eq "$EXPECTED_BYTES" ] || \
    die "image size mismatch: expected $EXPECTED_BYTES bytes, got $ACTUAL_BYTES"

mv "$PART_IMG" "$OUT_IMG"
(
    cd "$OUT_DIR"
    sha256sum "$ROOTFS_IMAGE_NAME" > "$ROOTFS_IMAGE_NAME.sha256"
)

{
    printf 'debian_suite=%s\n' "$DEBIAN_SUITE"
    printf 'architecture=arm64\n'
    printf 'variant=minbase\n'
    printf 'init_system=sysvinit-core\n'
    printf 'packages=%s\n' "$PACKAGES"
    printf 'rootfs_populated_kib=%s\n' "$ROOTFS_KIB"
    printf 'image_size_bytes=%s\n' "$ACTUAL_BYTES"
    printf 'image_label=linux-rootfs\n'
    printf 'ssh_user=root\n'
    printf 'usb0_ipv4=172.16.42.1/24\n'
    printf 'host_usb_ipv4=172.16.42.2/24\n'
    printf 'fstab_tmpfs=/tmp /var/log /var/cache/apt/archives\n'
    printf 'built_utc=%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
} > "$OUT_DIR/linux-rootfs-build-info.txt"

printf '\nRootfs image complete:\n'
ls -lh "$OUT_IMG" "$OUT_IMG.sha256" "$OUT_DIR/linux-rootfs-build-info.txt"
printf 'SSH: ssh root@172.16.42.1 after setting host USB interface to 172.16.42.2/24\n'