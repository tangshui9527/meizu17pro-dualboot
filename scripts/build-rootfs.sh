#!/bin/sh
# Build an 850 MiB Debian arm64 (minbase) ext4 loop image for m2091.
#
# This script only creates a regular file on the host (default out/linux-rootfs.img).
# It never touches a block device, never formats the phone's custom partition, and
# never touches userdata. Deploying the image to /vendor/custom/linux-rootfs.img is
# a separate, explicit step.
#
# Recommended invocation (Docker Desktop / arm64 Docker host):
#   sh scripts/build-rootfs.sh
#
# Optional env:
#   M2091_OUT_DIR=<repo>/out             output directory (image is linux-rootfs.img)
#   DEBIAN_SUITE=bookworm|trixie          default bookworm
#   DEBIAN_MIRROR=http://deb.debian.org/debian
#   ROOTFS_SIZE_MB=850                    image size in MiB
#   ROOTFS_ROOT_PASSWORD=meizu            root debug password (change it after first login)
#   SSH_PUBKEY_FILE=/path/to/id_ed25519.pub  optional root authorized key
#   ROOTFS_EXTRA_PACKAGES="curl git"      optional extra apt packages
#   ROOTFS_BUILDER=docker|native          default docker
#   ROOTFS_DOCKER_PLATFORM=linux/arm64    default linux/arm64
#   ROOTFS_WORK_DIR=<host tmp dir>        native builder work dir (default out/.cache/rootfs-work)
#
# Requirements for the default Docker path:
#   - Docker with arm64 support (native on Apple Silicon; binfmt/qemu on x86_64)
#   - Network access for debootstrap and apt
# Native path requirements: Linux aarch64 host or Debian/Ubuntu host with qemu-user-static,
# root privileges, debootstrap, e2fsprogs, and script dependencies.

set -eu

SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
REPO_DIR=$(CDPATH='' cd -- "$SCRIPT_DIR/.." && pwd)
OUT_DIR=${M2091_OUT_DIR:-"$REPO_DIR/out"}
mkdir -p "$OUT_DIR"
OUT_DIR=$(CDPATH='' cd -- "$OUT_DIR" && pwd)

DEBIAN_SUITE=${DEBIAN_SUITE:-bookworm}
DEBIAN_MIRROR=${DEBIAN_MIRROR:-http://deb.debian.org/debian}
ROOTFS_SIZE_MB=${ROOTFS_SIZE_MB:-850}
ROOT_PASSWORD=${ROOTFS_ROOT_PASSWORD:-meizu}
ROOTFS_EXTRA_PACKAGES=${ROOTFS_EXTRA_PACKAGES:-}
ROOTFS_BUILDER=${ROOTFS_BUILDER:-docker}
ROOTFS_DOCKER_PLATFORM=${ROOTFS_DOCKER_PLATFORM:-linux/arm64}
ROOTFS_IMAGE_NAME=linux-rootfs.img
OUT_IMG="$OUT_DIR/$ROOTFS_IMAGE_NAME"
INNER_SCRIPT="$SCRIPT_DIR/rootfs-debian-inner.sh"

die() {
    printf 'ERROR: %s\n' "$*" >&2
    exit 1
}

case "$DEBIAN_SUITE" in
    bookworm|trixie) ;;
    *) die "DEBIAN_SUITE must be bookworm or trixie (got: $DEBIAN_SUITE)" ;;
esac

case "$ROOTFS_SIZE_MB" in
    ''|*[!0-9]*) die "ROOTFS_SIZE_MB must be an integer" ;;
esac
[ "$ROOTFS_SIZE_MB" -ge 512 ] || die "ROOTFS_SIZE_MB is too small (minimum 512)"

[ -f "$INNER_SCRIPT" ] || die "Missing inner builder: $INNER_SCRIPT"

case "$OUT_IMG" in
    /dev/*) die "Refusing to write an image under /dev: $OUT_IMG" ;;
esac
if [ -b "$OUT_IMG" ]; then
    die "Refusing to overwrite a block device: $OUT_IMG"
fi

SSH_PUBKEY=""
if [ -n "${SSH_PUBKEY_FILE:-}" ]; then
    [ -r "$SSH_PUBKEY_FILE" ] || die "SSH_PUBKEY_FILE is not readable: $SSH_PUBKEY_FILE"
    SSH_PUBKEY=$(cat "$SSH_PUBKEY_FILE")
fi

export DEBIAN_SUITE DEBIAN_MIRROR ROOTFS_SIZE_MB ROOT_PASSWORD
export ROOTFS_EXTRA_PACKAGES SSH_PUBKEY ROOTFS_IMAGE_NAME

printf 'Building Debian %s arm64 minbase rootfs -> %s\n' "$DEBIAN_SUITE" "$OUT_IMG"
printf 'Image size: %s MiB (loop image, ext4, no partition table)\n' "$ROOTFS_SIZE_MB"

if [ "$ROOTFS_BUILDER" = "docker" ]; then
    command -v docker >/dev/null 2>&1 || \
        die "docker not found. Install Docker with arm64 support, or use ROOTFS_BUILDER=native on a prepared arm64 Debian/Ubuntu host."
    docker info >/dev/null 2>&1 || die "Docker daemon is not running."

    BUILDER_IMAGE=${ROOTFS_BUILDER_IMAGE:-"debian:${DEBIAN_SUITE}-slim"}
    printf 'Builder container: %s (%s)\n' "$BUILDER_IMAGE" "$ROOTFS_DOCKER_PLATFORM"

    # The inner script is mounted read-only; only the output directory is writable.
    docker run --rm \
        --platform "$ROOTFS_DOCKER_PLATFORM" \
        -e DEBIAN_SUITE \
        -e DEBIAN_MIRROR \
        -e ROOTFS_SIZE_MB \
        -e ROOT_PASSWORD \
        -e ROOTFS_EXTRA_PACKAGES \
        -e SSH_PUBKEY \
        -e ROOTFS_IMAGE_NAME \
        -e OUT_DIR=/out \
        -e WORK_DIR=/work \
        -v "$INNER_SCRIPT:/usr/local/bin/m2091-rootfs-inner.sh:ro" \
        -v "$OUT_DIR:/out" \
        "$BUILDER_IMAGE" \
        /bin/sh /usr/local/bin/m2091-rootfs-inner.sh
elif [ "$ROOTFS_BUILDER" = "native" ]; then
    [ "$(uname -s)" = "Linux" ] || die "ROOTFS_BUILDER=native requires Linux"
    [ "$(id -u)" = "0" ] || die "ROOTFS_BUILDER=native requires root (for debootstrap + mknod inside the rootfs)"
    command -v debootstrap >/dev/null 2>&1 || die "debootstrap not found on native host"
    command -v mke2fs >/dev/null 2>&1 || die "e2fsprogs (mke2fs) not found on native host"
    WORK_DIR=${ROOTFS_WORK_DIR:-"$OUT_DIR/.cache/rootfs-work"}
    mkdir -p "$WORK_DIR"
    OUT_DIR="$OUT_DIR" WORK_DIR="$WORK_DIR" /bin/sh "$INNER_SCRIPT"
else
    die "ROOTFS_BUILDER must be 'docker' or 'native' (got: $ROOTFS_BUILDER)"
fi

[ -f "$OUT_IMG" ] || die "Builder finished without producing $OUT_IMG"

EXPECTED_BYTES=$((ROOTFS_SIZE_MB * 1048576))
ACTUAL_BYTES=$(wc -c < "$OUT_IMG" | tr -d ' ')
[ "$ACTUAL_BYTES" -eq "$EXPECTED_BYTES" ] || \
    die "Output image size mismatch: expected $EXPECTED_BYTES bytes, got $ACTUAL_BYTES"

if command -v sha256sum >/dev/null 2>&1; then
    SHA=$(sha256sum "$OUT_IMG" | awk '{print $1}')
    printf '%s  %s\n' "$SHA" "$(basename -- "$OUT_IMG")" > "$OUT_IMG.sha256"
elif command -v shasum >/dev/null 2>&1; then
    SHA=$(shasum -a 256 "$OUT_IMG" | awk '{print $1}')
    printf '%s  %s\n' "$SHA" "$(basename -- "$OUT_IMG")" > "$OUT_IMG.sha256"
else
    SHA="(no host sha256 tool)"
fi

printf '\nRootfs image ready:\n'
ls -lh "$OUT_IMG" "$OUT_IMG.sha256"
printf 'SHA-256: %s\n' "$SHA"
if [ -f "$OUT_DIR/linux-rootfs-build-info.txt" ]; then
    printf 'Build info: %s/linux-rootfs-build-info.txt\n' "$OUT_DIR"
fi
printf '\nNext (do NOT format the custom partition):\n'
printf '  adb push "%s" /data/local/tmp/linux-rootfs.img\n' "$OUT_IMG"
printf "  adb shell \"su -c 'cp /data/local/tmp/linux-rootfs.img /vendor/custom/linux-rootfs.img'\"\n"
printf '  host USB setup: set the host USB network interface to 172.16.42.2/24, then ssh root@172.16.42.1\n'
printf 'Default debug root password: %s (change it after first login)\n' "$ROOT_PASSWORD"