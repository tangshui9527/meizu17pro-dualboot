# Phase 3 notes — locked Branch A + custom loop-image architecture

These are the frozen Phase 3 design decisions for **Meizu 17 Pro (m2091 / SM8250 / kona)**.
The bootloader was verified unlocked; the device is A-only single-slot with a dedicated 64 MiB `recovery` partition. No partition on the phone is formatted, repartitioned, or written by the host build scripts in this repository.

## Locked software stack

- **Kernel:** Linux **7.3.8** from the linux-stable tree (tag `v7.3.8`; use `KERNEL_TAG=v7.3.8`).
- **Rootfs:** **Debian arm64 `minbase`** (`bookworm` by default, `trixie` selectable), built with `debootstrap --arch=arm64 --variant=minbase`.
- **Init:** `sysvinit-core` (smaller and simpler than systemd for a headless rootfs); `initscripts`, `ifupdown`, and sysvinit init scripts are enabled in the image.
- **Initramfs:** static AArch64 BusyBox with `losetup`, `switch_root`, `mdev`, `telnetd`, `ip`, and basic filesystem tools.
- **Boot target:** dedicated `recovery` partition (64 MiB), **Branch A**.

## Rootfs storage decision — `custom` loop image

- Carrier partition: existing unencrypted `custom` (ext4, 1 GiB, Android mounts it at `/vendor/custom`; ~951 MiB free in the read-only probe).
- **Never reformat `custom`.** Keep the existing directory tree intact so Android remains unaffected.
- Image file path on the phone: `/vendor/custom/linux-rootfs.img`.
- Image format: raw ext4 filesystem image, **no partition table**, **850 MiB** (`850 * 1024 * 1024` bytes), leaving ~100 MiB headroom in `custom`.
- Rollback is simply removing the single file `/vendor/custom/linux-rootfs.img` (and restoring `recovery.img` if `recovery` was flashed).
- `cache` (512 MiB, mounted `/cache`) is not used. `super`, `metadata`, and especially `userdata` are never touched.

## Boot and routing flow (Branch A)

1. **Normal power-on:** untouched `boot` + Android `super` + `userdata` → Flyme/Android.
2. **`Vol+ + Power` or Android `reboot recovery`:** bootloader boots `recovery` → mainline `Image.gz-dtb` + `initramfs.cpio.gz`.
3. **Initramfs `/init`, in strict order:**
   1. Mount `devtmpfs`, `proc`, `sysfs`, `devpts`, `tmpfs` for `/run` and `/tmp`; mount pstore if available.
   2. Locate `misc` (`/dev/block/by-name/misc` or sysfs `PARTNAME=misc`), read the first 32 bytes. If they contain `boot-recovery`, zero **only** the 32-byte BCB command field at offset 0 with `dd ... bs=1 count=32 conv=notrunc` and `sync`. The rest of `misc` is untouched. This prevents a recovery boot loop.
   3. Configure ConfigFS USB gadget **before** mounting the rootfs: ECM network (fallback RNDIS) + ACM serial, device IP `172.16.42.1/24`; start emergency `telnetd` and serial console shell. A failed rootfs mount still leaves an emergency shell.
   4. Wait for UFS and the `custom` partition (up to 30 s), mounting it read-write at `/mnt/custom`.
   5. Verify `/mnt/custom/linux-rootfs.img`, attach it to `/dev/loop0` with `losetup`, mount ext4 at `/newroot`.
   6. Move `/mnt/custom` to `/newroot/mnt/custom` (`mount --move`) and move `/dev`, `/proc`, `/sys`, `/run`, `/tmp` into `/newroot`.
   7. `exec switch_root /newroot /sbin/init` → Debian arm64.
4. **Inside Debian Linux:** ordinary `reboot` sees BCB already cleared → bootloader returns to Android. No `misc` write is needed at shutdown beyond the early cleanup.
5. If `custom` or `linux-rootfs.img` is missing/corrupt, `/init` logs the error, clears BCB, and stays in the emergency shell instead of looping.

## Rootfs build pipeline (`scripts/build-rootfs.sh`)

The script builds a regular file on the host (default `out/linux-rootfs.img`); it never opens a phone block device and never formats a partition.

- Outer script: `scripts/build-rootfs.sh`.
- Inner builder (run in an arm64 builder container): `scripts/rootfs-debian-inner.sh`.
- Default builder: Docker `debian:<suite>-slim` with `--platform linux/arm64`; on Apple Silicon this is native, on x86_64 it needs Docker Desktop/binfmt QEMU. On a non-arm64 builder, the inner script installs `qemu-user-static` and copies `qemu-aarch64-static` into the rootfs for chroot configuration.
- `debootstrap --arch=arm64 --variant=minbase --foreign --components=main <suite> /work/rootfs http://deb.debian.org/debian`, then second-stage configuration.

Space optimizations:

- `/etc/dpkg/dpkg.cfg.d/01_nodoc` excludes `/usr/share/doc/*` (copyrights preserved), `/usr/share/man/*`, `/usr/share/info/*`, groff/lintian/linda, and all locale catalogs except `en*` and `C*`.
- Only `en_US.UTF-8` is generated via `locale-gen`; `C.UTF-8` is built into glibc.
- `apt-get clean`, `/var/lib/apt/lists/*` and cached `.deb` files are removed before packing.
- `/etc/fstab` mounts `/tmp`, `/var/log`, and `/var/cache/apt/archives` as `tmpfs` so logs/caches never consume the 850 MiB image.
- Target populated rootfs size is kept around 300 MiB; the script aborts if the populated tree leaves less than 64 MiB headroom in the image.

Installed package set (plus `locales`, `initscripts`, `ifupdown` needed by the configuration):

`sysvinit-core`, `openssh-server`, `iproute2`, `iputils-ping`, `isc-dhcp-client`, `wpasupplicant`, `iw`, `ca-certificates`, `vim-tiny`, `usbutils`, `i2c-tools`, `evtest`, `locales`.

Preset configuration:

- `/etc/network/interfaces`: `usb0` static `172.16.42.1/24` (host side should use `172.16.42.2/24`).
- SSH: `PermitRootLogin yes`, `PasswordAuthentication yes`, `PubkeyAuthentication yes`; generated host keys; root password from `ROOTFS_ROOT_PASSWORD` (default `meizu` — change after first login). Pass `SSH_PUBKEY_FILE=/path/to/key.pub` to bake in a public key.
- `/etc/fstab`: tmpfs for `/tmp` (512M), `/var/log` (128M), `/var/cache/apt/archives` (256M).
- Wi-Fi files are prepared as examples (`/etc/wpa_supplicant/wpa_supplicant.conf.example`, `/etc/network/interfaces.wlan0.example`); firmware still needs extraction from the phone's vendor partition into `/lib/firmware`.

Usage:

```bash
sh scripts/build-rootfs.sh
# optional:
DEBIAN_SUITE=trixie ROOTFS_ROOT_PASSWORD='change-me' \
SSH_PUBKEY_FILE="$HOME/.ssh/id_ed25519.pub" sh scripts/build-rootfs.sh
```

Deploy the completed image without formatting `custom`:

```bash
adb push out/linux-rootfs.img /data/local/tmp/linux-rootfs.img
adb shell "su -c 'cp /data/local/tmp/linux-rootfs.img /vendor/custom/linux-rootfs.img'"
```

## Initramfs build pipeline (`scripts/build-initramfs.sh`)

- Compiles a static AArch64 BusyBox (or uses `BUSYBOX_BIN=/path/to/busybox`) with `CONFIG_STATIC=y`, `LOSETUP`, `SWITCH_ROOT`, `MOUNT`, `MDEV`, `IP`, `TELNETD`, `MODPROBE`, `ASH`, etc.
- Packs a newc cpio archive with Python (including `/dev/console` and `/dev/null` device nodes) and gzips it to `out/initramfs.cpio.gz`.
- Embedded `/init` implements: early 32-byte BCB cleanup, ConfigFS USB gadget ECM (or RNDIS fallback) + ACM at `172.16.42.1/24`, emergency telnetd/serial shell, wait for `custom`, mount `/mnt/custom`, `losetup /dev/loop0 /mnt/custom/linux-rootfs.img`, mount `/newroot`, `mount --move /mnt/custom /newroot/mnt/custom`, move pseudo filesystems, `switch_root /newroot /sbin/init`.
- Optional `M2091_INITRAMFS_MODULES_DIR` copies modules into `/lib/modules`; kernel config below builds the critical drivers in (`=y`), so no modules are required for the M1 path.

Usage:

```bash
sh scripts/build-initramfs.sh
# prebuilt static AArch64 busybox:
# BUSYBOX_BIN=/path/to/busybox-aarch64-static sh scripts/build-initramfs.sh
```

## Linux 7.3.8 kernel configuration and DTS template

- Config fragment: `configs/linux-7.3.8-m2091.config`, merged over `arch/arm64/configs/defconfig`.
- DTS template: `dts/sm8250-meizu-m2091.dts`.
- Build helper: `scripts/build-kernel-m2091.sh` (clones `gregkh/linux` tag `v7.3.8`, merges the fragment, copies the DTS into `arch/arm64/boot/dts/qcom/`, builds `Image.gz` + DTB, concatenates `Image.gz-dtb`).

Key config symbols made explicitly built-in (`=y`):

- RPMh clock/power domain and SoC basics: `QCOM_CLK_RPMH`, `QCOM_RPMHPD`, `QCOM_RPMH`, `QCOM_SMEM`, `QCOM_SMD_RPM`, `QCOM_LLCC`, `REGULATOR_QCOM_RPMH`, `INTERCONNECT_QCOM_SM8250`, `PINCTRL_SM8250`.
- UART: `SERIAL_QCOM_GENI`, `SERIAL_QCOM_GENI_CONSOLE`, `QCOM_GENI_SE`.
- UFS: `SCSI_UFS_QCOM` (defconfig has `=m`; fragment forces `=y`), `SCSI_UFSHCD`, `SCSI_UFSHCD_PLATFORM`, `PHY_QCOM_QMP_UFS`.
- USB gadget: `USB_DWC3_QCOM`, `USB_CONFIGFS` (defconfig has `=m`; fragment forces `=y`), `USB_CONFIGFS_ECM`, `USB_CONFIGFS_RNDIS`, `USB_CONFIGFS_ACM`, `USB_CONFIGFS_SERIAL`, `CONFIGFS_FS`, `PHY_QCOM_QMP_USB`, `PHY_QCOM_QMP_COMBO`, `PHY_QCOM_QUSB2`.
- Rootfs storage: `EXT4_FS`, `BLK_DEV_LOOP`, `TMPFS`, `DEVTMPFS`.
- Crash logs: `PSTORE`, `PSTORE_RAM`, `PSTORE_CONSOLE`, `PSTORE_PMSG`.

DTS M1 template state:

- Debug UART: `&uart12` at `0xa90000` (`serial0`, `console=ttyMSM0,115200n8`, `earlycon=msm_geni_serial,0xa90000`), `&qupv3_id_1` enabled.
- UFS: `&ufs_mem_hc` at `0x1d84000`, `&ufs_mem_phy` at `0x1d87000`, with provisional regulator mapping.
- USB: `&usb_1` (`0xa6f8800`) + `&usb_1_dwc3` (`0xa600000`) in `peripheral` mode, `&usb_1_hsphy` + `&usb_1_qmpphy`.
- pstore: real stock `ramoops_region` mapped at `ramoops@9f800000`, 2 MiB, `no-map`; vendor record-size/console-size are 512 KiB each, and Linux adds a 512 KiB `pmsg` region inside the same 2 MiB range.
- Memory: real stock m2091 DT memory/reg layout (8 GiB): `0x80000000 + 0x3bb00000`, `0xc0000000 + 0xc0000000`, `0x180000000 + 0x100000000`.
- Key: stock m2091 DT confirms volume-up on `&pm8150_gpios 6`, active low, `KEY_VOLUMEUP`, 15 ms debounce, wakeup.
- PMIC fixed rails remain provisional until verified against the vendor DTBO/regulator list.
- Panel and touch are intentionally commented as M2 placeholders: panel `qcom,mdss_dsi_meizu_amoled_cmd` (1080x2340, 90/120/60 Hz cmd mode); touch Synaptics `synaptics_dsx_i2c` at Android I2C-5 `0x20`, which maps to mainline `&i2c13` at `0xa94000` (physical `/soc/i2c@a94000/synaptics_dsx@20`), input `/dev/input/event4`. Stock DT shows touch IRQ = TLMM GPIO 63, reset = TLMM GPIO 62, power-delay 200 ms, reset-active 10 ms, reset-delay 100 ms; touch supplies are PM8150 LDO13 (`avdd-supply`) and PM8150A LDO1 (`vdd-supply`).

## Packaging into the 64 MiB recovery partition

### Stock m2091 `recovery.img` header facts (read from verified backup)

Parsed from `backups/m2091-20261216-035727/recovery.img` on 2026-12-16:

- Android boot header **version 2**, page size **4096**, header_size **1660**.
- `kernel_addr = 0x8000`, `ramdisk_addr = 0x01000000`, `tags_addr = 0x100`, `second = 0`.
- Stock cmdline: `console=ttyMSM0,115200n8 earlycon=msm_geni_serial,0xa90000 androidboot.hardware=qcom androidboot.console=ttyMSM0 androidboot.memcg=1 lpm_levels.sleep_disabled=1 video=vfb:640x400,bpp=32,memsize=3072000 msm_rtb.filter=0x237 service_locator.enable=1 androidboot.usbcontroller=a600000.dwc3 swiotlb=2048 loop.max_part=7 cgroup.memory=nokmem,nosocket reboot=panic_warm buildvariant=user`
- Stock recovery carries a separate **dtb** section (`dtb_size = 1,574,079`, `dtb_addr = 0x01f00000`) and a separate **recovery_dtbo** section (`recovery_dtbo_size = 2,215,999`, `recovery_dtbo_offset = 0x036e3000`); file is padded to the full 64 MiB partition.
- Therefore packaging must decide explicitly whether to pass `--dtb sm8250-meizu-m2091.dtb` (stock layout) or use the kernel-appended `Image.gz-dtb`, and whether to retain/zero `recovery_dtbo`. Validate with `fastboot boot` before ever flashing `recovery`.

Expected inputs after builds:

- `out/kernel/Image.gz-dtb` = `Image.gz` followed by `sm8250-meizu-m2091.dtb` (and `sm8250-meizu-m2091.dtb` separately)
- `out/initramfs.cpio.gz`

Package with `mkbootimg` using header v2 / page size 4096 / offsets above / stock cmdline, verify the output is <= 64 MiB, and preferably test with `fastboot boot` before ever flashing `recovery`. Do not flash `boot` or any Android partition.

## Verified local build artifacts (2026-12-16, in ignored `out/`)

- `out/kernel/`: Linux `v7.3.8` commit `5c986616994475d0e5f56f22dfddd2fadcd2c07b`, `Image.gz` 15,839,304 bytes, `sm8250-meizu-m2091.dtb` 116,497 bytes, `Image.gz-dtb` exact concatenation (15,955,801 bytes), `kernel.config` with all required symbols `=y`.
- `out/initramfs.cpio.gz`: 1.1 MiB, static AArch64 BusyBox 1.36.1 (2.1 MiB), cpio newc/gzip valid.
- `out/linux-rootfs.img`: 850 MiB (891,289,600 bytes), ext4 label `linux-rootfs`, Debian bookworm arm64 minbase + sysvinit, populated tree 242,620 KiB, used blocks ~236.5 MiB, SHA-256 `d0d175738c753e4abf96eee119c8912560dbf1967769f4b6dc69878466c5880d`.
- Artifacts are intentionally gitignored; CI can regenerate them via the three build workflows.

## Safety and rollback

- **userdata is strictly off-limits** — no format, resize, mount, or write.
- **Do not format `custom`** — only create/replace the single regular file `linux-rootfs.img`.
- Boot-chain backup is verified at `backups/m2091-20261216-035727/`: `boot`, `dtbo`, `vbmeta`, `vbmeta_system`, `misc`, `recovery`, `persist`; all SHA-256 checks passed. Keep an offline copy.
- Never flash `recovery` until the new image is verified and backed up. Restore path is `fastboot flash recovery backups/.../recovery.img` (only after confirming the image is valid).
- Normal reboot after Linux returns to Android because `/init` clears the 32-byte BCB command field before `switch_root`.

## Milestones and open items

1. **M1 (headless bring-up):** UART + ramoops + UFS + USB3 ConfigFS gadget; SSH into Debian at `172.16.42.1` and inspect `/proc/iomem`, `/sys/kernel/debug`, pstore logs.
2. **M2 (display + touch):** port the Meizu AMOLED panel initialization sequence from vendor DTBO/kernel into a mainline DRM panel driver; add Synaptics DSX touch node on `&i2c13` with exact GPIOs from vendor DTBO; verify key GPIOs.
3. **M3 (wireless/GPU):** extract ath11k/WCN3990 firmware from vendor partitions into `/lib/firmware`, configure Wi-Fi; add Freedreno/Adreno 650 acceleration.

Open items before any phone write: verify real memory map, UFS/USB regulator rails, ramoops address, touch/key GPIOs, and boot-image header fields from the stock `recovery.img` backup.