#!/bin/sh
# Build a statically linked AArch64 kexec-tools binary for the m2091 initramfs.
# Requires an aarch64-linux-gnu cross toolchain and a Linux host (CI Ubuntu 24.04).
set -eu

SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
REPO_DIR=$(CDPATH='' cd -- "$SCRIPT_DIR/.." && pwd)
OUT_DIR=${M2091_OUT_DIR:-"$REPO_DIR/out"}
KEXEC_VERSION=${KEXEC_VERSION:-2.0.29}
CROSS_COMPILE=${CROSS_COMPILE:-aarch64-linux-gnu-}
WORK_DIR=${WORK_DIR:-/tmp/kexec-tools-build}
mkdir -p "$OUT_DIR"

die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

command -v "${CROSS_COMPILE}gcc" >/dev/null 2>&1 || \
    die "cross compiler ${CROSS_COMPILE}gcc not found"

mkdir -p "$WORK_DIR"
tarball="$WORK_DIR/kexec-tools-$KEXEC_VERSION.tar.xz"
if [ ! -s "$tarball" ]; then
    url="https://cdn.kernel.org/pub/linux/utils/kernel/kexec/kexec-tools-$KEXEC_VERSION.tar.xz"
    printf 'Downloading %s\n' "$url" >&2
    curl -fL --retry 3 "$url" -o "$tarball"
fi
rm -rf "$WORK_DIR/kexec-tools-$KEXEC_VERSION"
tar -xJf "$tarball" -C "$WORK_DIR"

(
    cd "$WORK_DIR/kexec-tools-$KEXEC_VERSION"
    # --without-zlib keeps the binary self-contained: /init gunzips the stock
    # Flyme kernel with BusyBox before invoking kexec -l on the raw Image.
    ./configure \
        --host=aarch64-linux-gnu \
        --build=x86_64-linux-gnu \
        --without-xen \
        --without-zlib \
        --without-lzma \
        LDFLAGS="-static" \
        CFLAGS="-O2"
    make -j"$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 2)"
)

out="$OUT_DIR/kexec-aarch64-static"
cp "$WORK_DIR/kexec-tools-$KEXEC_VERSION/build/sbin/kexec" "$out"
chmod 0755 "$out"

# Sanity checks: AArch64 ELF and no PT_INTERP (statically linked).
magic=$(dd if="$out" bs=1 count=4 2>/dev/null | od -An -tx1 | tr -d ' \n')
machine=$(dd if="$out" bs=1 skip=18 count=2 2>/dev/null | od -An -tx1 | tr -d ' \n')
[ "$magic" = "7f454c46" ] || die "kexec output is not an ELF: $out"
[ "$machine" = "b700" ] || die "kexec output is not AArch64 (machine=$machine): $out"
if command -v readelf >/dev/null 2>&1; then
    if readelf -l "$out" 2>/dev/null | grep -q 'INTERP'; then
        die "kexec output still has a dynamic loader (not static)"
    fi
fi
if command -v file >/dev/null 2>&1; then
    file "$out"
    file "$out" | grep -Eq 'statically linked|static-pie' || die "kexec is not statically linked"
fi
ls -lh "$out"
sha256sum "$out" 2>/dev/null || shasum -a 256 "$out"