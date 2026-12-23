#!/bin/sh
# Fetch Linux v7.3.8 (or KERNEL_TAG) arm64 and build the m2091 bring-up kernel.
#
# Outputs under <repo>/out/kernel/:
#   Image.gz
#   sm8250-meizu-m2091.dtb
#   Image.gz-dtb      (Image.gz + DTB concatenated for Qualcomm Android boot image)
#   .config
#   kernel-commit.txt
#
# Safety: host-side build only; never flashes or writes to the phone.

set -eu

SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
REPO_DIR=$(CDPATH='' cd -- "$SCRIPT_DIR/.." && pwd)

KERNEL_TAG=${KERNEL_TAG:-v7.3.8}
KERNEL_REMOTE=${KERNEL_REMOTE:-https://github.com/gregkh/linux.git}
KERNEL_TREE=${KERNEL_TREE:-"$REPO_DIR/linux"}
CROSS_COMPILE=${CROSS_COMPILE:-aarch64-linux-gnu-}
OUT_ROOT=${M2091_OUT_DIR:-"$REPO_DIR/out"}
OUT_DIR="$OUT_ROOT/kernel"
DTS_SRC="$REPO_DIR/dts/sm8250-meizu-m2091.dts"
CONFIG_FRAGMENT="$REPO_DIR/configs/linux-7.3.8-m2091.config"
DTS_NAME=sm8250-meizu-m2091.dts
DTB_NAME=sm8250-meizu-m2091.dtb

die() {
    printf 'ERROR: %s\n' "$*" >&2
    exit 1
}

[ -f "$DTS_SRC" ] || die "Missing DTS: $DTS_SRC"
[ -f "$CONFIG_FRAGMENT" ] || die "Missing config fragment: $CONFIG_FRAGMENT"
mkdir -p "$OUT_ROOT" "$OUT_DIR"
command -v "${CROSS_COMPILE}gcc" >/dev/null 2>&1 || \
    die "Cross compiler ${CROSS_COMPILE}gcc not found"
command -v git >/dev/null 2>&1 || die "git not found"

if [ ! -d "$KERNEL_TREE/.git" ]; then
    mkdir -p "$(dirname -- "$KERNEL_TREE")"
    printf 'Cloning %s at %s\n' "$KERNEL_REMOTE" "$KERNEL_TAG"
    git clone --depth 1 --branch "$KERNEL_TAG" "$KERNEL_REMOTE" "$KERNEL_TREE"
else
    printf 'Using existing kernel tree: %s\n' "$KERNEL_TREE"
fi

cd "$KERNEL_TREE"
KERNEL_COMMIT=$(git rev-parse HEAD)
printf 'Kernel tree HEAD: %s\n' "$KERNEL_COMMIT"

# Install the m2091 DTS and register it for dtbs builds.
cp "$DTS_SRC" "arch/arm64/boot/dts/qcom/$DTS_NAME"

# Bring-up diagnostic: initialize fbmem/fbcon and register simplefb before
# arch_initcall_sync DT population, so fbcon can paint boot/panic text onto
# the bootloader continuous-splash framebuffer before pinctrl or other
# drivers probe.
if ! grep -q "arch_initcall(simplefb_driver_init)" drivers/video/fbdev/simplefb.c; then
    patch -p1 < "$REPO_DIR/patches/0001-fbdev-early-init.patch"
fi
# TrustZone-safe TLMM direction reads: secure pins SError-panic on direct reads.
if ! grep -q "asynchronous SError and panics" drivers/pinctrl/qcom/pinctrl-msm.c; then
    patch -p1 < "$REPO_DIR/patches/0002-msm-gpio-scm-direction.patch"
fi
# Experiment A (m2091 GPU): skipping the SECVID_TRUST_CNTL write, which
# hard-hangs this device (TZ/XPU violation) when zap-shader is unavailable.
if ! grep -q "m2091 experiment A" drivers/gpu/drm/msm/adreno/a6xx_gpu.c; then
    patch -p1 < "$REPO_DIR/patches/0003-a6xx-skip-secvid-trust-cntl.patch"
fi
# m2091 GPU zap shader: load into dynamically allocated coherent memory
# (the upstream gpu_mem carveout at 0x8681a000 hangs TZ) and fall back safely
# if PAS auth fails, so a failed attempt never bricks the boot.
if ! grep -q "m2091_zap_dyn" drivers/gpu/drm/msm/adreno/adreno_gpu.c; then
    patch -p1 < "$REPO_DIR/patches/0010-m2091-gpu-zap-dynamic-dma.patch"
fi
# DSI 7nm PLL: power up the PHY digital top together with PLL bias so
# early clock reparenting can lock the PLL without boot warnings.
if ! grep -q "data |= DSI_7nm_PHY_CMN_CTRL_0_DIGTOP_PWRDN_B" \
    drivers/gpu/drm/msm/dsi/phy/dsi_phy_7nm.c; then
    patch -p1 < "$REPO_DIR/patches/0011-m2091-dsi-7nm-power-digtop.patch"
fi
# Touch (Synaptics S3706B via rmi4 + GPI DMA), Meizu m2091 DSI panel driver,
# and PM8150B FG gen4 / SMB5 charger (bypass charging) drivers.
if [ ! -f drivers/gpu/drm/panel/panel-meizu-m2091.c ]; then
    patch -p1 < "$REPO_DIR/patches/0004-m2091-touch-panel-power-bringup.patch"
fi
if ! grep -q "$DTB_NAME" arch/arm64/boot/dts/qcom/Makefile; then
    # shellcheck disable=SC2016  # literal Makefile variable
    printf 'dtb-$(CONFIG_ARCH_QCOM) += %s\n' "$DTB_NAME" >> arch/arm64/boot/dts/qcom/Makefile
fi

make ARCH=arm64 CROSS_COMPILE="$CROSS_COMPILE" defconfig
scripts/kconfig/merge_config.sh -m .config "$CONFIG_FRAGMENT"
make ARCH=arm64 CROSS_COMPILE="$CROSS_COMPILE" olddefconfig

# Fail early if a required built-in symbol was dropped or made modular.
for sym in \
    CONFIG_ARCH_QCOM CONFIG_SCSI_UFS_QCOM CONFIG_USB_DWC3_QCOM \
    CONFIG_USB_CONFIGFS CONFIG_USB_CONFIGFS_ECM CONFIG_USB_CONFIGFS_RNDIS \
    CONFIG_USB_CONFIGFS_ACM CONFIG_EXT4_FS CONFIG_BLK_DEV_LOOP \
    CONFIG_PSTORE CONFIG_PSTORE_RAM; do
    if ! grep -q "^${sym}=y$" .config; then
        printf 'ERROR: required symbol %s is not built-in (=y)\n' "$sym" >&2
        grep "^${sym}=" .config >&2 || true
        exit 1
    fi
done

make -j"$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 2)" \
    ARCH=arm64 CROSS_COMPILE="$CROSS_COMPILE" Image.gz
make -j"$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 2)" \
    ARCH=arm64 CROSS_COMPILE="$CROSS_COMPILE" dtbs
# Build modules (ath11k/mhi/mac80211/cfg80211/... are =m) and stage an
# installable modules tarball for the Debian side.
make -j"$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 2)" \
    ARCH=arm64 CROSS_COMPILE="$CROSS_COMPILE" modules
MODULES_STAGING="$OUT_DIR/modules"
rm -rf "$MODULES_STAGING"
mkdir -p "$MODULES_STAGING"
make ARCH=arm64 CROSS_COMPILE="$CROSS_COMPILE" \
    INSTALL_MOD_PATH="$MODULES_STAGING" modules_install
tar -C "$MODULES_STAGING" -cf "$OUT_DIR/modules.tar" lib/modules

IMG_SRC="arch/arm64/boot/Image.gz"
DTB_SRC="arch/arm64/boot/dts/qcom/$DTB_NAME"
[ -f "$IMG_SRC" ] || die "Kernel Image.gz was not produced"
[ -f "$DTB_SRC" ] || die "DTB $DTB_NAME was not produced"

mkdir -p "$OUT_DIR"
cp "$IMG_SRC" "$OUT_DIR/Image.gz"
cp "$DTB_SRC" "$OUT_DIR/$DTB_NAME"
cat "$OUT_DIR/Image.gz" "$OUT_DIR/$DTB_NAME" > "$OUT_DIR/Image.gz-dtb"
cp .config "$OUT_DIR/kernel.config"
printf '%s\n' "$KERNEL_COMMIT" > "$OUT_DIR/kernel-commit.txt"

{
    printf 'kernel_tag=%s\n' "$KERNEL_TAG"
    printf 'kernel_commit=%s\n' "$KERNEL_COMMIT"
    printf 'cross_compile=%s\n' "$CROSS_COMPILE"
    printf 'dts=%s\n' "$DTS_NAME"
    printf 'dtb=%s\n' "$DTB_NAME"
    printf 'built_utc=%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
} > "$OUT_DIR/kernel-build-info.txt"

printf '\nKernel build complete:\n'
ls -lh "$OUT_DIR/Image.gz" "$OUT_DIR/$DTB_NAME" "$OUT_DIR/Image.gz-dtb"
printf 'Build info: %s/kernel-build-info.txt\n' "$OUT_DIR"